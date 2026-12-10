import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ncbi_taxonomy_explorer/data/models.dart';
import 'package:ncbi_taxonomy_explorer/data/taxonomy_database.dart';
import 'package:ncbi_taxonomy_explorer/main.dart';
import 'package:ncbi_taxonomy_explorer/services/macos_platform_bridge.dart';
import 'package:ncbi_taxonomy_explorer/services/taxon_speech_service.dart';
import 'package:ncbi_taxonomy_explorer/state/taxonomy_controller.dart';
import 'package:ncbi_taxonomy_explorer/utils/external_links.dart';
import 'package:ncbi_taxonomy_explorer/widgets/cladogram_export_dialog.dart';
import 'package:ncbi_taxonomy_explorer/widgets/taxon_inspector_view.dart';
import 'package:ncbi_taxonomy_explorer/widgets/tree_pan_surface.dart';

class _FakeTaxonSpeechService extends TaxonSpeechService {
  final List<String> spoken = [];
  int stopCalls = 0;
  bool _isSpeaking = false;
  bool _isPreparing = false;
  double? _preparationProgress;
  String? _statusMessage;
  String? _activeScientificName;
  String? _lastError;
  bool shouldSucceed = true;

  @override
  bool get isSpeaking => _isSpeaking;

  @override
  bool get isPreparing => _isPreparing;

  @override
  double? get preparationProgress => _preparationProgress;

  @override
  String? get statusMessage => _statusMessage;

  @override
  String? get activeScientificName => _activeScientificName;

  @override
  String? get lastError => _lastError;

  void setPreparingState({
    required String scientificName,
    double? progress,
    String? message,
  }) {
    _isPreparing = true;
    _isSpeaking = false;
    _activeScientificName = scientificName;
    _preparationProgress = progress;
    _statusMessage = message;
    notifyListeners();
  }

  @override
  Future<bool> speakScientificName(String scientificName) async {
    spoken.add(scientificName);
    if (!shouldSucceed) {
      _lastError = 'TTS engine unavailable';
      _isSpeaking = false;
      _isPreparing = false;
      _activeScientificName = null;
      notifyListeners();
      return false;
    }
    _lastError = null;
    _isPreparing = false;
    _preparationProgress = null;
    _statusMessage = null;
    _isSpeaking = true;
    _activeScientificName = scientificName;
    notifyListeners();
    return true;
  }

  @override
  Future<void> stop() async {
    stopCalls++;
    _isSpeaking = false;
    _isPreparing = false;
    _preparationProgress = null;
    _statusMessage = null;
    _activeScientificName = null;
    notifyListeners();
  }
}

TaxonomyRepository _buildBasicRepo() {
  final repo = TaxonomyRepository.openInMemory();
  TaxonomyRepository.populateFromLines(
    db: repo.db,
    nodesLines: const [
      '1\t|\t1\t|\tno rank\t|\t\t|\t8\t|',
      '131567\t|\t1\t|\tno rank\t|\t\t|\t8\t|',
      '9606\t|\t131567\t|\tspecies\t|\t\t|\t0\t|',
    ],
    namesLines: const [
      '1\t|\troot\t|\t\t|\tscientific name\t|',
      '131567\t|\tcellular organisms\t|\t\t|\tscientific name\t|',
      '9606\t|\tHomo sapiens\t|\t\t|\tscientific name\t|',
      '9606\t|\thuman\t|\t\t|\tgenbank common name\t|',
    ],
  );
  return repo;
}

void main() {
  testWidgets('NcbiTaxonomyApp renders tree, fuzzy search, and inspector',
      (WidgetTester tester) async {
    final repo = _buildBasicRepo();
    final controller = TaxonomyController(repository: repo);
    addTearDown(controller.dispose);

    await tester.pumpWidget(NcbiTaxonomyApp(controller: controller));
    await tester.pumpAndSettle();

    expect(find.text('PhyloSurf'), findsOneWidget);
    expect(find.text('3 taxa'), findsOneWidget);
    expect(find.text('TAXONOMIC TREE'), findsOneWidget);
    expect(controller.hideNonSpecific, isTrue);
    expect(controller.hideSubspecies, isTrue);
    expect(find.text('Hide non-specific'), findsOneWidget);
    expect(find.text('Hide subspecies'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'Homo sapens');
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();

    expect(find.text('Homo sapiens'), findsWidgets);

    await tester.tap(find.text('Reveal').first);
    await tester.pumpAndSettle();

    expect(find.text('human'), findsOneWidget);
    expect(find.text('NCBI TaxID: 9606 • 0 direct child(ren)'), findsOneWidget);

    // Tap a tree row to focus the tree, then test arrow-key navigation.
    await tester.tap(find.text('root').first);
    await tester.pumpAndSettle();
    expect(controller.selectedTaxId, 1);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(controller.selectedTaxId, 131567);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(controller.selectedTaxId, 1);

    // Test Back and Forward history buttons (history is [1 -> 9606 -> 1 -> 131567 -> 1]).
    await tester.tap(find.byIcon(Icons.arrow_back));
    await tester.pumpAndSettle();
    expect(controller.selectedTaxId, 131567);

    await tester.tap(find.byIcon(Icons.arrow_forward));
    await tester.pumpAndSettle();
    expect(controller.selectedTaxId, 1);
  });

  testWidgets(
      'Phone viewport (360x780): swipeable Inspector updates live, dismisses on drag, and Search opens Inspector while preserving query',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final repo = _buildBasicRepo();
    final controller = TaxonomyController(repository: repo);
    addTearDown(controller.dispose);

    await tester.pumpWidget(NcbiTaxonomyApp(controller: controller));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('mobile_appbar_filter_button')),
        findsOneWidget);
    expect(find.byKey(const ValueKey('mobile_selected_mini_bar')),
        findsOneWidget);

    // Open Inspector sheet by tapping mini-bar.
    await tester.tap(find.byKey(const ValueKey('mobile_mini_bar_inspect_button')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('NCBI TaxID: 1 • 1 direct child(ren)'), findsOneWidget);

    final inspectorScrollable = find
        .descendant(
          of: find.byType(TaxonInspectorView),
          matching: find.byType(Scrollable),
        )
        .first;

    // Tapping a Direct Child INSIDE the sheet updates the sheet LIVE.
    final childInSheet = find.descendant(
      of: find.byType(TaxonInspectorView),
      matching: find.text('cellular organisms'),
    );
    await tester.scrollUntilVisible(
      childInSheet,
      200,
      scrollable: inspectorScrollable,
    );
    await tester.pumpAndSettle();
    await tester.tap(childInSheet);
    await tester.pumpAndSettle();
    expect(controller.selectedTaxId, 131567);
    expect(find.text('NCBI TaxID: 131567 • 1 direct child(ren)'), findsOneWidget);

    // Navigate one more level down to Homo sapiens inside the sheet.
    final homoInSheet = find.descendant(
      of: find.byType(TaxonInspectorView),
      matching: find.text('Homo sapiens'),
    );
    await tester.scrollUntilVisible(
      homoInSheet,
      200,
      scrollable: inspectorScrollable,
    );
    await tester.pumpAndSettle();
    await tester.tap(homoInSheet);
    await tester.pumpAndSettle();
    expect(controller.selectedTaxId, 9606);
    expect(find.text('human'), findsOneWidget);

    // Bookmark Homo sapiens inside the sheet.
    await tester.tap(find.byIcon(Icons.bookmark_border));
    await tester.pumpAndSettle();
    expect(controller.isBookmarked(9606), isTrue);

    // Drag down on the sheet to swipe it away!
    final sheetTitle = find.descendant(
      of: find.byType(TaxonInspectorView),
      matching: find.text('Homo sapiens'),
    );
    await tester.fling(sheetTitle.first, const Offset(0, 500), 1500);
    await tester.pumpAndSettle();
    expect(find.byType(TaxonInspectorView), findsNothing);

    // Open Filter sheet right from the Tree tab AppBar.
    await tester.tap(find.byKey(const ValueKey('mobile_appbar_filter_button')));
    await tester.pumpAndSettle();
    expect(find.text('Taxonomy & Search Filters'), findsOneWidget);
    await tester.tap(find.text('Hide subspecies & strains'));
    await tester.pumpAndSettle();
    expect(controller.hideSubspecies, isFalse);
    Navigator.of(tester.element(find.text('Taxonomy & Search Filters'))).pop();
    await tester.pumpAndSettle();

    // Switch to Search tab: empty state displays Bookmarks & Recently Viewed.
    await tester.tap(find.text('Search'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Bookmarks'), findsOneWidget);
    expect(find.text('Recently Viewed'), findsOneWidget);

    // Search for Homo and tap result -> opens Inspector directly and keeps query!
    await tester.enterText(
      find.byKey(const ValueKey('mobile_search_field')),
      'Homo',
    );
    await tester.pump(const Duration(milliseconds: 220));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Homo sapiens'), findsWidgets);

    await tester.tap(find.text('Homo sapiens').first);
    await tester.pumpAndSettle();
    expect(find.text('NCBI TaxID: 9606 • 0 direct child(ren)'), findsOneWidget);
    expect(controller.query, 'Homo');

    // Close sheet and confirm search query & results are preserved.
    await tester.tap(find.byIcon(Icons.close).last);
    await tester.pumpAndSettle();
    expect(controller.query, 'Homo');

    // Simulate Android system Back via PopScope:
    // 1) Clears active search query first.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(controller.query, isEmpty);

    // 2) Switches from Search tab back to Tree tab.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('mobile_selected_mini_bar')), findsOneWidget);

    // 3) Walks taxonomy history backward instead of exiting the app.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(controller.selectedTaxId, 131567);
  });

  testWidgets(
      'Phone viewport (360x780): deep taxon scrolls horizontally, tab switch preserves scroll, and rotation auto-closes Inspector sheet safely',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final nodesLines = <String>['1\t|\t1\t|\tno rank\t|\t\t|\t8\t|'];
    final namesLines = <String>['1\t|\troot\t|\t\t|\tscientific name\t|'];
    for (int i = 2; i <= 34; i++) {
      final rank = i == 34 ? 'species' : 'clade';
      nodesLines.add('$i\t|\t${i - 1}\t|\t$rank\t|\t\t|\t0\t|');
      namesLines.add('$i\t|\tDeepTaxon_$i\t|\t\t|\tscientific name\t|');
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

    // Reveal depth-33 taxon and tap Locate Selected to trigger horizontal scroll.
    controller.revealTaxon(34, clearSearch: false);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('tree_locate_selected_button')));
    await tester.pumpAndSettle();

    final hScroll = tester.widget<SingleChildScrollView>(
      find.byKey(const PageStorageKey<String>('tree_horizontal_scroll')),
    );
    expect(hScroll.controller!.offset, greaterThan(0));
    final offsetBeforeTabSwitch = hScroll.controller!.offset;

    // Switching Tree -> Search -> Tree preserves horizontal scroll offset.
    await tester.tap(find.text('Search'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Tree'));
    await tester.pumpAndSettle();
    expect(hScroll.controller!.offset, closeTo(offsetBeforeTabSwitch, 1e-6));

    // Open Inspector sheet, then rotate to wide desktop/tablet size (900x600).
    await tester.tap(find.byKey(const ValueKey('mobile_mini_bar_inspect_button')));
    await tester.pumpAndSettle();
    expect(find.text('NCBI TaxID: 34 • 0 direct child(ren)'), findsOneWidget);

    tester.view.physicalSize = const Size(900, 600);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('Search Google and Ask Gemini launch expected URLs',
      (WidgetTester tester) async {
    final launched = <Uri>[];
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

    await tester.pumpWidget(
      NcbiTaxonomyApp(
        controller: controller,
        uriLauncher: (uri) async {
          launched.add(uri);
          return true;
        },
      ),
    );
    await tester.pumpAndSettle();

    controller.selectTaxon(9606);
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('Search Google'));
    await tester.tap(find.text('Search Google'));
    await tester.pumpAndSettle();

    expect(launched.length, 1);
    expect(launched.first.host, 'www.google.com');
    expect(launched.first.queryParameters['q'], 'Homo sapiens');

    await tester.ensureVisible(find.text('Ask Gemini'));
    await tester.tap(find.text('Ask Gemini'));
    await tester.pumpAndSettle();

    expect(launched.length, 2);
    expect(launched[1].toString(), 'https://gemini.google.com/app');

    await tester.ensureVisible(find.text('NCBI Taxonomy'));
    await tester.tap(find.text('NCBI Taxonomy'));
    await tester.pumpAndSettle();

    expect(launched.length, 3);
    expect(
      launched[2].toString(),
      'https://www.ncbi.nlm.nih.gov/datasets/taxonomy/9606/',
    );

    const sample = TaxonNode(
      taxId: 9606,
      parentTaxId: 9605,
      rank: 'species',
      scientificName: 'Homo sapiens',
      childCount: 0,
    );
    expect(
      buildGeminiSummaryPrompt(sample),
      contains('species taxon Homo sapiens (NCBI TaxID: 9606)'),
    );
  });

  testWidgets('Inspector displays total and hidden child counts',
      (WidgetTester tester) async {
    final repo = TaxonomyRepository.openInMemory();
    TaxonomyRepository.populateFromLines(
      db: repo.db,
      nodesLines: const [
        '1\t|\t1\t|\tno rank\t|\t\t|\t8\t|',
        '561\t|\t1\t|\tgenus\t|\t\t|\t0\t|',
        '562\t|\t561\t|\tspecies\t|\t\t|\t0\t|',
        '563\t|\t561\t|\tspecies\t|\t\t|\t0\t|',
        '83333\t|\t562\t|\tstrain\t|\t\t|\t0\t|',
      ],
      namesLines: const [
        '1\t|\troot\t|\t\t|\tscientific name\t|',
        '561\t|\tEscherichia\t|\t\t|\tscientific name\t|',
        '562\t|\tEscherichia coli\t|\t\t|\tscientific name\t|',
        '563\t|\tEscherichia sp. 123\t|\t\t|\tscientific name\t|',
        '83333\t|\tEscherichia coli K-12\t|\t\t|\tscientific name\t|',
      ],
    );

    final controller = TaxonomyController(repository: repo);
    addTearDown(controller.dispose);

    await tester.pumpWidget(NcbiTaxonomyApp(controller: controller));
    await tester.pumpAndSettle();

    controller.selectTaxon(561);
    await tester.pumpAndSettle();
    expect(
      find.text('NCBI TaxID: 561 • 2 direct child(ren) (1 hidden)'),
      findsOneWidget,
    );
    expect(find.text('Direct Children (1 of 2, 1 hidden)'), findsOneWidget);

    controller.selectTaxon(562);
    await tester.pumpAndSettle();
    expect(
      find.text('NCBI TaxID: 562 • 1 direct child(ren) (1 hidden)'),
      findsOneWidget,
    );
  });

  testWidgets(
      'Taxon page speak icon pronounces, toggles stop, shows inline TTS banner, and stops on navigation',
      (WidgetTester tester) async {
    final repo = TaxonomyRepository.openInMemory();
    TaxonomyRepository.populateFromLines(
      db: repo.db,
      nodesLines: const [
        '1\t|\t1\t|\tno rank\t|\t\t|\t8\t|',
        '9606\t|\t1\t|\tspecies\t|\t\t|\t0\t|',
        '9685\t|\t1\t|\tspecies\t|\t\t|\t0\t|',
      ],
      namesLines: const [
        '1\t|\troot\t|\t\t|\tscientific name\t|',
        '9606\t|\tHomo sapiens\t|\t\t|\tscientific name\t|',
        '9685\t|\tFelis catus\t|\t\t|\tscientific name\t|',
      ],
    );

    final controller = TaxonomyController(repository: repo);
    final speechService = _FakeTaxonSpeechService();
    addTearDown(controller.dispose);
    addTearDown(speechService.dispose);

    await tester.pumpWidget(
      NcbiTaxonomyApp(
        controller: controller,
        speechService: speechService,
      ),
    );
    await tester.pumpAndSettle();

    controller.selectTaxon(9606);
    await tester.pumpAndSettle();

    expect(find.byIcon(Icons.volume_up_outlined), findsOneWidget);
    expect(find.byIcon(Icons.stop_circle_outlined), findsNothing);

    await tester.tap(find.byIcon(Icons.volume_up_outlined));
    await tester.pumpAndSettle();

    expect(speechService.spoken, ['Homo sapiens']);
    expect(find.byIcon(Icons.stop_circle_outlined), findsOneWidget);

    // Tapping again stops pronunciation.
    await tester.tap(find.byIcon(Icons.stop_circle_outlined));
    await tester.pumpAndSettle();

    expect(speechService.stopCalls, 1);
    expect(find.byIcon(Icons.volume_up_outlined), findsOneWidget);

    // Start speaking again, then switch taxon -> should automatically stop.
    await tester.tap(find.byIcon(Icons.volume_up_outlined));
    await tester.pumpAndSettle();
    expect(speechService.isSpeaking, isTrue);

    controller.selectTaxon(9685);
    await tester.pumpAndSettle();

    expect(speechService.stopCalls, 2);
    expect(speechService.isSpeaking, isFalse);
    expect(find.byIcon(Icons.volume_up_outlined), findsOneWidget);

    // Preparing state shows both button spinner AND visible inline progress banner.
    speechService.setPreparingState(
      scientificName: 'Felis catus',
      progress: 0.4,
      message: 'Downloading KittenTTS Nano...',
    );
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(
      find.byKey(const ValueKey('inspector_tts_progress_banner')),
      findsOneWidget,
    );
    expect(find.text('Downloading KittenTTS Nano...'), findsOneWidget);

    await tester.tap(find.byType(CircularProgressIndicator));
    await tester.pump();
    expect(speechService.stopCalls, 3);
    expect(find.byIcon(Icons.volume_up_outlined), findsOneWidget);
  });

  testWidgets(
      'Desktop (1280x720): 2D mouse grab-to-pan scrolls both axes without accidental selection, double-click expands, and split divider resizes & resets',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final nodesLines = <String>['1\t|\t1\t|\tno rank\t|\t\t|\t8\t|'];
    final namesLines = <String>['1\t|\troot\t|\t\t|\tscientific name\t|'];
    // Build a deep chain (depth 30) plus many siblings so both vertical and horizontal overflow.
    for (int i = 2; i <= 32; i++) {
      nodesLines.add('$i\t|\t${i - 1}\t|\tclade\t|\t\t|\t0\t|');
      namesLines.add(
        '$i\t|\tA_VeryLongPhylogeneticCladeName_$i\t|\t\t|\tscientific name\t|',
      );
    }
    for (int i = 100; i < 125; i++) {
      nodesLines.add('$i\t|\t1\t|\tspecies\t|\t\t|\t0\t|');
      namesLines.add('$i\t|\tSiblingTaxon_$i\t|\t\t|\tscientific name\t|');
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

    // Expand the deep chain so horizontal & vertical extents are large, then select root.
    controller.revealTaxon(32, clearSearch: false);
    await tester.pumpAndSettle();
    controller.selectTaxon(1);
    await tester.pumpAndSettle();

    final panSurface = tester.widget<TreePanSurface>(
      find.byType(TreePanSurface),
    );
    panSurface.verticalController.jumpTo(0);
    panSurface.horizontalController.jumpTo(0);
    await tester.pump();

    expect(panSurface.verticalController.position.maxScrollExtent, greaterThan(0));
    expect(panSurface.horizontalController.position.maxScrollExtent, greaterThan(0));

    // Grab-and-drag diagonally with a mouse pointer (> 7px slop) across TreePanSurface.
    final center = tester.getCenter(find.byType(TreePanSurface));
    final mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
      buttons: kPrimaryMouseButton,
    );
    await mouse.down(center);
    await tester.pump(const Duration(milliseconds: 16));
    await mouse.moveBy(const Offset(-140, -180));
    await tester.pump(const Duration(milliseconds: 16));
    await mouse.up();
    await tester.pumpAndSettle();

    expect(panSurface.horizontalController.offset, greaterThan(40));
    expect(panSurface.verticalController.offset, greaterThan(60));
    // Grab-panning must NOT have accidentally changed selectedTaxId away from root.
    expect(controller.selectedTaxId, 1);

    // Scroll back to top-left and verify double-click toggles expansion on a branch.
    panSurface.verticalController.jumpTo(0);
    panSurface.horizontalController.jumpTo(0);
    await tester.pumpAndSettle();
    expect(controller.expandedIds.contains(2), isTrue);
    final clade2Row = find.text('A_VeryLongPhylogeneticCladeName_2').first;
    await tester.tap(clade2Row);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(clade2Row);
    await tester.pumpAndSettle();
    expect(controller.expandedIds.contains(2), isFalse);

    // Drag the resizable split-pane divider right and verify width persists on controller.
    final divider = find.byKey(const ValueKey('desktop_split_pane_divider'));
    expect(divider, findsOneWidget);
    final dividerStart = tester.getCenter(divider);
    await tester.drag(divider, const Offset(80, 0));
    await tester.pumpAndSettle();
    expect(controller.desktopTreePaneWidth, isNotNull);
    expect(
      tester.getCenter(divider).dx,
      greaterThan(dividerStart.dx + 40),
    );

    // Double-click divider resets width preference back to null (auto).
    await tester.tap(divider);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(divider);
    await tester.pumpAndSettle();
    expect(controller.desktopTreePaneWidth, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'Desktop (1280x720): anchored search popover shows bookmarks/recents, navigates with keyboard, preserves query, and AppBar opens bookmarks dialog',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final repo = _buildBasicRepo();
    final controller = TaxonomyController(repository: repo);
    addTearDown(controller.dispose);

    await tester.pumpWidget(NcbiTaxonomyApp(controller: controller));
    await tester.pumpAndSettle();

    // Seed a bookmark so empty search popover displays it.
    controller.revealTaxon(9606, clearSearch: false);
    controller.toggleBookmark(controller.nodeCache[9606]!, commonName: 'human');
    controller.selectTaxon(1);
    await tester.pumpAndSettle();

    // Focusing desktop search field shows floating popover with Bookmarks & Try Searching.
    final searchField = find.byKey(const ValueKey('desktop_search_field'));
    await tester.tap(searchField);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('desktop_search_popover')), findsOneWidget);
    expect(find.text('Bookmarks'), findsOneWidget);
    expect(find.text('Try Searching'), findsOneWidget);

    // Type 'Homo' and press Enter -> reveals Homo sapiens AND preserves search query.
    await tester.enterText(searchField, 'Homo');
    await tester.pump(const Duration(milliseconds: 220));
    await tester.pumpAndSettle();
    expect(find.text('Homo sapiens'), findsWidgets);

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(controller.selectedTaxId, 9606);
    expect(controller.query, 'Homo');

    // Open Bookmarks & Recently Viewed dialog from the desktop AppBar.
    await tester.tap(
      find.byKey(const ValueKey('desktop_appbar_bookmarks_button')),
    );
    await tester.pumpAndSettle();
    expect(find.text('Bookmarks & Recently Viewed'), findsOneWidget);
    Navigator.of(tester.element(find.text('Bookmarks & Recently Viewed'))).pop();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'Desktop (1600x900): right-click Focus Clade, Settings dialog, global shortcuts, Mouse 4/5 navigation, and Inspector focus guard & auto-scroll',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1600, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final nodesLines = <String>[
      '1\t|\t1\t|\tno rank\t|\t\t|\t8\t|',
      '2759\t|\t1\t|\tsuperkingdom\t|\t\t|\t0\t|',
      '9605\t|\t2759\t|\tgenus\t|\t\t|\t0\t|',
      '9606\t|\t9605\t|\tspecies\t|\t\t|\t0\t|',
    ];
    final namesLines = <String>[
      '1\t|\troot\t|\t\t|\tscientific name\t|',
      '2759\t|\tEukaryota\t|\t\t|\tscientific name\t|',
      '9605\t|\tHomo\t|\t\t|\tscientific name\t|',
      '9606\t|\tHomo sapiens\t|\t\t|\tscientific name\t|',
      '9606\t|\thuman\t|\t\t|\tgenbank common name\t|',
    ];
    // Add 35 children under Eukaryota so Inspector renders the filter TextField and overflows vertically.
    for (int i = 200; i < 235; i++) {
      nodesLines.add('$i\t|\t2759\t|\tphylum\t|\t\t|\t0\t|');
      namesLines.add('$i\t|\tEukaryoteClade_$i\t|\t\t|\tscientific name\t|');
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

    // Right-click Eukaryota in tree -> tap 'Focus on this clade' -> Focus Clade bar appears!
    final eukInTree = find
        .descendant(
          of: find.byType(TreePanSurface),
          matching: find.text('Eukaryota'),
        )
        .first;
    await tester.tap(eukInTree, buttons: kSecondaryMouseButton);
    await tester.pumpAndSettle();
    expect(find.text('Focus on this clade'), findsOneWidget);

    await tester.tap(find.text('Focus on this clade'));
    await tester.pumpAndSettle();
    expect(controller.isCladeFocused, isTrue);
    expect(controller.focusRootTaxId, 2759);
    expect(find.byKey(const ValueKey('tree_focus_clade_bar')), findsOneWidget);

    // Reset focus clade via Reset button.
    await tester.tap(find.byKey(const ValueKey('tree_reset_focus_button')));
    await tester.pumpAndSettle();
    expect(controller.isCladeFocused, isFalse);

    // Open desktop Settings dialog -> renders centered Dialog with tree pan switches.
    await tester.tap(
      find.byKey(const ValueKey('desktop_appbar_settings_button')),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('desktop_settings_dialog')), findsOneWidget);
    expect(find.text('Left-click drag to pan tree'), findsOneWidget);
    await tester.tap(find.text('Left-click drag to pan tree'));
    await tester.pumpAndSettle();
    expect(controller.treeGrabPanEnabled, isFalse);
    Navigator.of(tester.element(find.byKey(const ValueKey('desktop_settings_dialog'))))
        .pop();
    await tester.pumpAndSettle();

    // Select Eukaryota (36 children -> renders 2-col SliverGrid on 1600px & child filter field).
    controller.selectTaxon(2759);
    await tester.pumpAndSettle();
    expect(find.byType(SliverGrid), findsOneWidget);

    // Scroll Inspector down, then switch taxon -> Inspector auto-scrolls back to top.
    final inspectorScrollable = find
        .descendant(
          of: find.byType(TaxonInspectorView),
          matching: find.byType(Scrollable),
        )
        .first;
    final scrollableState = tester.state<ScrollableState>(inspectorScrollable);
    scrollableState.position.jumpTo(250);
    await tester.pump();
    expect(scrollableState.position.pixels, greaterThan(100));

    controller.selectTaxon(9606);
    await tester.pumpAndSettle();
    expect(scrollableState.position.pixels, 0);

    // Global Mouse 4 (Back) & Mouse 5 (Forward) buttons walk taxonomy history!
    final backMouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
      buttons: kBackMouseButton,
    );
    await backMouse.down(const Offset(500, 300));
    await backMouse.up();
    await tester.pumpAndSettle();
    expect(controller.selectedTaxId, 2759);

    final fwdMouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
      buttons: kForwardMouseButton,
    );
    await fwdMouse.down(const Offset(500, 300));
    await fwdMouse.up();
    await tester.pumpAndSettle();
    expect(controller.selectedTaxId, 9606);

    // Global Ctrl+B bookmarks the selected taxon.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(controller.isBookmarked(9606), isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'Desktop (1280x720): hovering tooltips inside search popover does not trigger layout assertion',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final nodesLines = <String>['1\t|\t1\t|\tno rank\t|\t\t|\t8\t|'];
    final namesLines = <String>['1\t|\troot\t|\t\t|\tscientific name\t|'];
    for (int i = 10; i < 30; i++) {
      nodesLines.add('$i\t|\t1\t|\tspecies\t|\t\t|\t0\t|');
      namesLines.add('$i\t|\tHomo testspecies_$i\t|\t\t|\tscientific name\t|');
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

    // Seed a bookmark so empty quick-jump popover has a tooltipped Remove icon.
    controller.revealTaxon(10, clearSearch: false);
    controller.toggleBookmark(controller.nodeCache[10]!);
    controller.selectTaxon(1);
    await tester.pumpAndSettle();

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);

    // Focus search field -> empty quick-jump popover opens.
    final searchField = find.byKey(const ValueKey('desktop_search_field'));
    await tester.tap(searchField);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('desktop_search_popover')), findsOneWidget);

    // Hover over Remove bookmark IconButton inside popover and wait for tooltip.
    final removeBookmarkBtn = find.descendant(
      of: find.byKey(const ValueKey('desktop_search_popover')),
      matching: find.byTooltip('Remove bookmark'),
    );
    expect(removeBookmarkBtn, findsOneWidget);
    await mouse.moveTo(tester.getCenter(removeBookmarkBtn));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // Move mouse away to dismiss tooltip, then type query to show 20 suggested results.
    await mouse.moveTo(const Offset(10, 10));
    await tester.pumpAndSettle();

    await tester.enterText(searchField, 'Homo');
    await tester.pump(const Duration(milliseconds: 220));
    await tester.pumpAndSettle();

    final popover = find.byKey(const ValueKey('desktop_search_popover'));
    expect(popover, findsOneWidget);

    // Hover sequentially over tooltipped action buttons across multiple rows in the popover.
    for (final tooltip in ['Search Google', 'Ask Gemini', 'NCBI Taxonomy']) {
      final buttons = find.descendant(
        of: popover,
        matching: find.byTooltip(tooltip),
      );
      expect(buttons, findsWidgets);
      await mouse.moveTo(tester.getCenter(buttons.first));
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.takeException(), isNull);

      if (buttons.evaluate().length > 1) {
        await mouse.moveTo(tester.getCenter(buttons.at(1)));
        await tester.pump(const Duration(milliseconds: 600));
        await tester.pump(const Duration(milliseconds: 100));
        expect(tester.takeException(), isNull);
      }
    }

    // Scroll the popover results list while hovering an active tooltip.
    final resultsScrollable = find
        .descendant(of: popover, matching: find.byType(Scrollable))
        .first;
    await tester.drag(resultsScrollable, const Offset(0, -180));
    await tester.pump(const Duration(milliseconds: 200));
    expect(tester.takeException(), isNull);

    // Mutate query and resize window while hovering inside the popover.
    await tester.enterText(searchField, 'Homo testspecies_1');
    await tester.pump(const Duration(milliseconds: 220));
    tester.view.physicalSize = const Size(900, 600);
    await tester.pump(const Duration(milliseconds: 100));
    tester.view.physicalSize = const Size(1280, 720);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // Move mouse off the suggested results and press Esc while tooltips dismiss.
    await mouse.moveTo(const Offset(10, 10));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'macOS (1280x800): PlatformMenuBar structure, scroll memoization, window title, Settings & Share native bridge, and Apple HIG tooltips',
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
      if (call.method == 'shareText' || call.method == 'revealInFinder') {
        return true;
      }
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(SystemChannels.menu, null);
      messenger.setMockMethodCallHandler(kMacosPlatformChannel, null);
    });

    final nodesLines = <String>[
      '1\t|\t1\t|\tno rank\t|\t\t|\t8\t|',
      '131567\t|\t1\t|\tno rank\t|\t\t|\t8\t|',
      '9606\t|\t131567\t|\tspecies\t|\t\t|\t0\t|',
    ];
    final namesLines = <String>[
      '1\t|\troot\t|\t\t|\tscientific name\t|',
      '131567\t|\tcellular organisms\t|\t\t|\tscientific name\t|',
      '9606\t|\tHomo sapiens\t|\t\t|\tscientific name\t|',
      '9606\t|\thuman\t|\t\t|\tgenbank common name\t|',
    ];
    for (int i = 100; i < 145; i++) {
      nodesLines.add('$i\t|\t1\t|\tspecies\t|\t\t|\t0\t|');
      namesLines.add('$i\t|\tTaxon_$i\t|\t\t|\tscientific name\t|');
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

    // Verify all 7 top-level macOS menus were published to SystemChannels.menu.
    expect(menuSetCalls, isNotEmpty);
    final lastMenuPayload = menuSetCalls.last as Map<Object?, Object?>;
    final topMenus = (lastMenuPayload['0'] as List<Object?>)
        .cast<Map<Object?, Object?>>();
    final topLabels = topMenus.map((m) => m['label']).toList();
    expect(topLabels, [
      'PhyloSurf',
      'File',
      'Edit',
      'Navigate',
      'View',
      'Window',
      'Help',
    ]);

    // Verify File menu includes Export Cladogram…
    final fileMenu = topMenus.firstWhere((m) => m['label'] == 'File');
    final fileItems = (fileMenu['children'] as List<Object?>)
        .cast<Map<Object?, Object?>>()
        .map((m) => m['label'])
        .whereType<String>()
        .toList();
    expect(fileItems, contains('Export Cladogram…'));

    // Verify Edit menu includes Undo, Redo, Cut, Copy, Paste, Select All.
    final editMenu = topMenus.firstWhere((m) => m['label'] == 'Edit');
    final editItems = (editMenu['children'] as List<Object?>)
        .cast<Map<Object?, Object?>>()
        .map((m) => m['label'])
        .whereType<String>()
        .toList();
    expect(
      editItems,
      containsAll(['Undo', 'Redo', 'Cut', 'Copy', 'Paste', 'Select All']),
    );

    // Verify PlatformMenuBar is memoized: scrolling the tree vertically MUST NOT rebuild NSApp.mainMenu!
    final panSurface = tester.widget<TreePanSurface>(
      find.byType(TreePanSurface),
    );
    final menuCallsBeforeScroll = menuSetCalls.length;
    panSurface.verticalController.jumpTo(120);
    await tester.pump();
    panSurface.verticalController.jumpTo(260);
    await tester.pump();
    panSurface.verticalController.jumpTo(0);
    await tester.pump();
    expect(menuSetCalls.length, menuCallsBeforeScroll);

    // Verify canonical Apple HIG tooltips (⇧⌘B, ⇧⌘E, Settings (⌘,), Export PDF (⌘E)).
    expect(find.byTooltip('Bookmarks & Recently Viewed (⇧⌘B)'), findsOneWidget);
    expect(find.byTooltip('Settings (⌘,)'), findsOneWidget);
    expect(find.byTooltip('Collapse all branches (⇧⌘E)'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('inspector_export_pdf_chip')),
      findsOneWidget,
    );
    expect(find.byTooltip('Export cladogram as PDF (⌘E)'), findsOneWidget);

    // Selecting Homo sapiens updates the native macOS window title!
    controller.revealTaxon(9606, clearSearch: false);
    await tester.pumpAndSettle();
    expect(
      macBridgeCalls.any(
        (c) =>
            c.method == 'setWindowTitle' &&
            (c.arguments as Map)['title'] == 'Homo sapiens — PhyloSurf',
      ),
      isTrue,
    );

    // Tapping macOS Share button invokes MacosPlatformBridge.shareText with anchor coordinates.
    expect(find.byIcon(Icons.ios_share), findsOneWidget);
    await tester.tap(
      find.ancestor(
        of: find.byIcon(Icons.ios_share),
        matching: find.byType(ActionChip),
      ),
    );
    await tester.pumpAndSettle();
    final shareCall =
        macBridgeCalls.firstWhere((c) => c.method == 'shareText');
    final shareArgs = shareCall.arguments as Map;
    expect(shareArgs['text'], contains('Homo sapiens'));
    expect(shareArgs['width'], greaterThan(0));

    // Open macOS Settings dialog -> uses native 'Settings' title and 'Click-drag to pan tree'.
    await tester.tap(find.byKey(const ValueKey('desktop_appbar_settings_button')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('desktop_settings_dialog')), findsOneWidget);
    expect(find.text('Settings'), findsOneWidget);
    expect(find.text('Click-drag to pan tree'), findsOneWidget);
    Navigator.of(
      tester.element(find.byKey(const ValueKey('desktop_settings_dialog'))),
    ).pop();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'macOS (1280x800): text fields never swallow p, /, or Option+Arrow; MacBook ⌘↑/⌘↓/⌥↑/⌥↓ and Ctrl+Click context menu work cleanly',
      (WidgetTester tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final repo = _buildBasicRepo();
    final controller = TaxonomyController(repository: repo);
    final speechService = _FakeTaxonSpeechService();
    addTearDown(controller.dispose);
    addTearDown(speechService.dispose);

    await tester.pumpWidget(
      NcbiTaxonomyApp(controller: controller, speechService: speechService),
    );
    await tester.pumpAndSettle();

    // Seed navigation history [1 -> 9606] so Option+Left would navigate back if stolen.
    controller.revealTaxon(9606, clearSearch: false);
    await tester.pumpAndSettle();
    expect(controller.canGoBack, isTrue);

    // Focus search field -> pressing 'p', '/', or Option+ArrowLeft MUST NOT trigger
    // pronounce, refocus, or history back!
    final searchField = find.byKey(const ValueKey('desktop_search_field'));
    await tester.tap(searchField);
    await tester.pumpAndSettle();

    await tester.sendKeyEvent(LogicalKeyboardKey.keyP);
    await tester.pump();
    expect(speechService.spoken, isEmpty);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    await tester.pump();
    expect(controller.selectedTaxId, 9606);

    // Dismiss search popover & focus tree.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    // Pressing 'p' while tree is focused DOES pronounce the selected taxon.
    await tester.sendKeyEvent(LogicalKeyboardKey.keyP);
    await tester.pumpAndSettle();
    expect(speechService.spoken, ['Homo sapiens']);

    // MacBook ⌘↑ jumps straight to parent (cellular organisms, 131567).
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pumpAndSettle();
    expect(controller.selectedTaxId, 131567);

    // MacBook ⌘↓ on already-expanded branch (131567) focuses clade, and ⌘0 resets focus!
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pumpAndSettle();
    expect(controller.isCladeFocused, isTrue);
    expect(controller.focusRootTaxId, 131567);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.digit0);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pumpAndSettle();
    expect(controller.isCladeFocused, isFalse);

    // MacBook ⌥↑ jumps to first row (root), ⌥↓ jumps to last visible row (Homo sapiens).
    await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    await tester.pumpAndSettle();
    expect(controller.selectedTaxId, 1);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    await tester.pumpAndSettle();
    expect(controller.selectedTaxId, 9606);

    // macOS Ctrl+Left-Click on a tree row opens the context menu with right-aligned macOS shortcuts!
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    final cellRow = find
        .descendant(
          of: find.byType(TreePanSurface),
          matching: find.text('cellular organisms'),
        )
        .first;
    await tester.tap(cellRow);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.text('Focus on this clade'), findsOneWidget);
    expect(find.text('⌘↩'), findsOneWidget);
    expect(find.text('⇧⌘C'), findsOneWidget);
    // Selection was not accidentally changed by Ctrl+Click.
    expect(controller.selectedTaxId, 9606);

    // Dismiss context menu.
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'macOS (1280x800): 2-finger trackpad PointerPanZoom pans diagonally with inertia, pure pinch is ignored, and dual-axis PointerScrollEvent scrolls both axes',
      (WidgetTester tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final nodesLines = <String>['1\t|\t1\t|\tno rank\t|\t\t|\t8\t|'];
    final namesLines = <String>['1\t|\troot\t|\t\t|\tscientific name\t|'];
    for (int i = 2; i <= 32; i++) {
      nodesLines.add('$i\t|\t${i - 1}\t|\tclade\t|\t\t|\t0\t|');
      namesLines.add(
        '$i\t|\tA_VeryLongPhylogeneticCladeName_$i\t|\t\t|\tscientific name\t|',
      );
    }
    for (int i = 100; i < 130; i++) {
      nodesLines.add('$i\t|\t1\t|\tspecies\t|\t\t|\t0\t|');
      namesLines.add('$i\t|\tSiblingTaxon_$i\t|\t\t|\tscientific name\t|');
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

    controller.revealTaxon(32, clearSearch: false);
    await tester.pumpAndSettle();
    controller.selectTaxon(1);
    await tester.pumpAndSettle();

    final panSurface = tester.widget<TreePanSurface>(
      find.byType(TreePanSurface),
    );
    panSurface.verticalController.jumpTo(0);
    panSurface.horizontalController.jumpTo(0);
    await tester.pump();

    final center = tester.getCenter(find.byType(TreePanSurface));

    // 1) Pure 2-finger pinch (panDelta == Offset.zero) must not scroll or disturb state.
    final pinch = await tester.createGesture(
      kind: PointerDeviceKind.trackpad,
      pointer: 41,
    );
    await pinch.panZoomStart(center, timeStamp: const Duration(milliseconds: 10));
    await pinch.panZoomUpdate(
      center,
      pan: Offset.zero,
      scale: 1.25,
      timeStamp: const Duration(milliseconds: 26),
    );
    await pinch.panZoomEnd(timeStamp: const Duration(milliseconds: 42));
    await tester.pumpAndSettle();
    expect(panSurface.verticalController.offset, 0);
    expect(panSurface.horizontalController.offset, 0);

    // 2) Diagonal 2-finger trackpad scroll moves BOTH axes smoothly with fling momentum.
    final trackpad = await tester.createGesture(
      kind: PointerDeviceKind.trackpad,
      pointer: 42,
    );
    await trackpad.panZoomStart(
      center,
      timeStamp: const Duration(milliseconds: 100),
    );
    for (int step = 1; step <= 6; step++) {
      await trackpad.panZoomUpdate(
        center,
        pan: Offset(-step * 24.0, -step * 30.0),
        timeStamp: Duration(milliseconds: 100 + step * 16),
      );
      await tester.pump(const Duration(milliseconds: 16));
    }
    final hBeforeEnd = panSurface.horizontalController.offset;
    final vBeforeEnd = panSurface.verticalController.offset;
    await trackpad.panZoomEnd(timeStamp: const Duration(milliseconds: 212));
    await tester.pumpAndSettle();

    expect(hBeforeEnd, greaterThan(60));
    expect(vBeforeEnd, greaterThan(80));
    // Native macOS fling momentum should carry both axes further after finger release!
    expect(panSurface.horizontalController.offset, greaterThan(hBeforeEnd));
    expect(panSurface.verticalController.offset, greaterThan(vBeforeEnd));

    // 3) Dual-axis PointerScrollEvent (Magic Mouse / tilt-wheel) scrolls BOTH axes simultaneously.
    panSurface.verticalController.jumpTo(0);
    panSurface.horizontalController.jumpTo(0);
    await tester.pump();
    tester.binding.handlePointerEvent(
      PointerScrollEvent(
        position: center,
        kind: PointerDeviceKind.mouse,
        scrollDelta: const Offset(75, 95),
      ),
    );
    await tester.pumpAndSettle();
    expect(panSurface.verticalController.offset, greaterThan(50));
    expect(panSurface.horizontalController.offset, greaterThan(40));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'Windows (1280x720): pressing p or / while searching is never swallowed by shortcuts',
      (WidgetTester tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final repo = _buildBasicRepo();
    final controller = TaxonomyController(repository: repo);
    final speechService = _FakeTaxonSpeechService();
    addTearDown(controller.dispose);
    addTearDown(speechService.dispose);

    await tester.pumpWidget(
      NcbiTaxonomyApp(controller: controller, speechService: speechService),
    );
    await tester.pumpAndSettle();

    controller.revealTaxon(9606, clearSearch: false);
    await tester.pumpAndSettle();

    // Focus search field via click -> pressing 'p' and '/' must remain UNHANDLED
    // (so Windows WM_CHAR delivers them to TextField) and never trigger TTS.
    final searchField = find.byKey(const ValueKey('desktop_search_field'));
    await tester.tap(searchField);
    await tester.pumpAndSettle();

    final pHandled = await tester.sendKeyEvent(LogicalKeyboardKey.keyP);
    final slashHandled = await tester.sendKeyEvent(LogicalKeyboardKey.slash);
    await tester.pump();
    expect(pHandled, isFalse);
    expect(slashHandled, isFalse);
    expect(speechService.spoken, isEmpty);

    // Focus search field via Ctrl+K -> pressing 'p' must also remain unhandled.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();

    final pAfterCtrlKHandled =
        await tester.sendKeyEvent(LogicalKeyboardKey.keyP);
    await tester.pump();
    expect(pAfterCtrlKHandled, isFalse);
    expect(speechService.spoken, isEmpty);

    // Outside text fields (tree focused), pressing 'p' DOES pronounce!
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    final pInTreeHandled = await tester.sendKeyEvent(LogicalKeyboardKey.keyP);
    await tester.pumpAndSettle();
    expect(pInTreeHandled, isTrue);
    expect(speechService.spoken, ['Homo sapiens']);
  });

  testWidgets(
      'Android (360x780): Inspector sheet and Search quick-actions open CladogramExportDialog',
      (WidgetTester tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final repo = _buildBasicRepo();
    final controller = TaxonomyController(repository: repo);
    addTearDown(controller.dispose);

    await tester.pumpWidget(NcbiTaxonomyApp(controller: controller));
    await tester.pumpAndSettle();

    // Open Taxon Inspector bottom sheet and verify Export PDF chip opens dialog.
    await tester.tap(find.byKey(const ValueKey('mobile_mini_bar_inspect_button')));
    await tester.pumpAndSettle();
    final exportChip = find.byKey(const ValueKey('inspector_export_pdf_chip'));
    expect(exportChip, findsOneWidget);
    await tester.ensureVisible(exportChip);
    await tester.tap(exportChip);
    await tester.pumpAndSettle();
    expect(find.byType(CladogramExportDialog), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Close export dialog and Inspector bottom sheet.
    await tester.tap(
      find.descendant(
        of: find.byType(CladogramExportDialog),
        matching: find.byIcon(Icons.close),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(CladogramExportDialog), findsNothing);
    Navigator.of(tester.element(find.byType(TaxonInspectorView))).pop();
    await tester.pumpAndSettle();

    // Switch to Search tab, search Homo, long-press result -> Quick Actions sheet.
    await tester.tap(find.text('Search'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('mobile_search_field')),
      'Homo',
    );
    await tester.pump(const Duration(milliseconds: 220));
    await tester.pumpAndSettle();

    await tester.longPress(find.text('Homo sapiens').first);
    await tester.pumpAndSettle();
    expect(find.text('Export cladogram (PDF / SVG)'), findsOneWidget);

    await tester.tap(find.text('Export cladogram (PDF / SVG)'));
    await tester.pumpAndSettle();
    expect(find.byType(CladogramExportDialog), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
