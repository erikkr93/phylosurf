import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ncbi_taxonomy_explorer/data/models.dart';
import 'package:ncbi_taxonomy_explorer/data/taxonomy_database.dart';
import 'package:ncbi_taxonomy_explorer/main.dart';
import 'package:ncbi_taxonomy_explorer/services/kitten_model_manager.dart';
import 'package:ncbi_taxonomy_explorer/services/kitten_taxon_speech_service.dart';
import 'package:ncbi_taxonomy_explorer/services/kitten_tts_worker.dart';
import 'package:ncbi_taxonomy_explorer/services/taxon_speech_service.dart';
import 'package:ncbi_taxonomy_explorer/state/taxonomy_controller.dart';
import 'package:ncbi_taxonomy_explorer/widgets/taxon_inspector_view.dart';

const KittenModelPaths _sampleKittenPaths = KittenModelPaths(
  directory: '/tmp/kitten',
  modelPath: '/tmp/kitten/model.onnx',
  voicesPath: '/tmp/kitten/voices.bin',
  tokensPath: '/tmp/kitten/tokens.txt',
);

class _ControllableKittenModelManager extends KittenModelManager {
  _ControllableKittenModelManager({super.spec});

  int? cachedSizeBytes;
  Completer<void>? deleteCompleter;
  Object? deleteError;
  Completer<KittenModelPaths>? ensureCompleter;

  @override
  Future<int?> getCachedModelSizeBytes() async => cachedSizeBytes;

  @override
  Future<void> deleteCachedModel() async {
    if (deleteCompleter != null) {
      await deleteCompleter!.future;
    }
    if (deleteError != null) {
      throw deleteError!;
    }
    cachedSizeBytes = null;
  }

  @override
  Future<KittenModelPaths> ensureModelReady({
    void Function(KittenModelProgress progress)? onProgress,
  }) async {
    onProgress?.call(
      const KittenModelProgress(
        stage: KittenModelStage.downloading,
        message: 'Downloading KittenTTS Nano (50%)...',
        fraction: 0.5,
      ),
    );
    if (ensureCompleter != null) {
      final paths = await ensureCompleter!.future;
      cachedSizeBytes = 63963136; // 61.0 MB
      return paths;
    }
    cachedSizeBytes = 63963136;
    return _sampleKittenPaths;
  }
}

class _FakeKittenSynthesizer implements KittenSynthesizer {
  bool _running = false;

  @override
  bool get isRunning => _running;

  @override
  Future<void> start(KittenModelPaths paths) async {
    _running = true;
  }

  @override
  Future<SynthesizedAudio> synthesize({
    required List<int> phonemeCodepoints,
    int sid = kDefaultKittenSpeakerId,
    double speed = kDefaultKittenSpeechSpeed,
  }) async {
    final samples = Float32List(128);
    for (var i = 0; i < samples.length; i++) {
      samples[i] = (i % 8) / 16.0;
    }
    return SynthesizedAudio(samples: samples, sampleRate: 24000);
  }

  @override
  void cancelPending() {}

  @override
  Future<void> close() async {
    _running = false;
  }
}

class _FakeWavAudioPlayer implements WavAudioPlayer {
  VoidCallback? _onComplete;
  int playCalls = 0;
  int stopCalls = 0;

  @override
  void setCompletionHandler(VoidCallback callback) {
    _onComplete = callback;
  }

  void completePlayback() {
    _onComplete?.call();
  }

  @override
  Future<void> playWavBytes(Uint8List wavBytes) async {
    playCalls++;
  }

  @override
  Future<void> stop() async {
    stopCalls++;
  }

  @override
  Future<void> dispose() async {
    _onComplete = null;
  }
}

class _SilentFallbackSpeechService extends TaxonSpeechService {
  @override
  bool get isSpeaking => false;

  @override
  String? get activeScientificName => null;

  @override
  String? get lastError => null;

  @override
  Future<bool> speakScientificName(String scientificName) async => false;

  @override
  Future<void> stop() async {}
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
  testWidgets(
      'P6-1: Settings sheet handles mid-clearCachedModel dismiss without setState-after-dispose, surfaces cache-clear errors, and tolerates custom model IDs',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final repo = _buildBasicRepo();
    final controller = TaxonomyController(repository: repo);
    final modelManager = _ControllableKittenModelManager(
      spec: KittenModelCatalog.miniV08,
    )..cachedSizeBytes = 63963136;
    final speechService = KittenTaxonSpeechService(
      modelManager: modelManager,
      synthesizer: _FakeKittenSynthesizer(),
      audioPlayer: _FakeWavAudioPlayer(),
      fallbackService: _SilentFallbackSpeechService(),
    );
    addTearDown(controller.dispose);
    addTearDown(speechService.dispose);

    await tester.pumpWidget(
      NcbiTaxonomyApp(
        controller: controller,
        speechService: speechService,
      ),
    );
    await tester.pumpAndSettle();

    // Open Settings with a custom model ID ('kitten-mini-en-v0_8') outside the
    // two SegmentedButton segments: must render cleanly with emptySelectionAllowed.
    await tester.tap(find.byKey(const ValueKey('desktop_appbar_settings_button')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('desktop_settings_dialog')), findsOneWidget);
    expect(find.text('61.0 MB'), findsOneWidget);

    // 1) Cache clear throwing FileSystemException shows SnackBar instead of crashing.
    modelManager.deleteError = const FileSystemException('Model file locked');
    await tester.ensureVisible(find.text('Clear Voice Cache'));
    await tester.tap(find.text('Clear Voice Cache'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.textContaining('Could not clear voice cache'), findsOneWidget);

    // 2) Dismissing Settings while clearCachedModel is suspended on a Completer
    // must NOT throw setState() called after dispose() when it completes.
    final pauseCompleter = Completer<void>();
    modelManager
      ..deleteError = null
      ..deleteCompleter = pauseCompleter;

    await tester.tap(find.text('Clear Voice Cache'));
    await tester.pump();

    Navigator.of(
      tester.element(find.byKey(const ValueKey('desktop_settings_dialog'))),
    ).pop();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('desktop_settings_dialog')), findsNothing);

    pauseCompleter.complete();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'P6-1: Tapping Test Voice in Settings shows live preparing/stop UI and refreshes Cached Model size automatically',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final repo = _buildBasicRepo();
    final controller = TaxonomyController(repository: repo);
    final ensureCompleter = Completer<KittenModelPaths>();
    final modelManager = _ControllableKittenModelManager()
      ..cachedSizeBytes = null
      ..ensureCompleter = ensureCompleter;
    final audioPlayer = _FakeWavAudioPlayer();
    final speechService = KittenTaxonSpeechService(
      modelManager: modelManager,
      synthesizer: _FakeKittenSynthesizer(),
      audioPlayer: audioPlayer,
      fallbackService: _SilentFallbackSpeechService(),
    );
    addTearDown(controller.dispose);
    addTearDown(speechService.dispose);

    await tester.pumpWidget(
      NcbiTaxonomyApp(
        controller: controller,
        speechService: speechService,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('desktop_appbar_settings_button')));
    await tester.pumpAndSettle();
    expect(find.text('Not downloaded yet'), findsOneWidget);
    expect(find.text('Test Voice'), findsOneWidget);
    expect(find.text('Clear Voice Cache'), findsNothing);

    final testVoiceBtn =
        find.byKey(const ValueKey('settings_test_voice_button'));
    await tester.ensureVisible(testVoiceBtn);
    await tester.tap(testVoiceBtn);
    await tester.pump();

    // Live preparing state updates Settings UI immediately.
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(
      find.text('Downloading KittenTTS Nano (50%)...'),
      findsOneWidget,
    );
    expect(find.text('Stop'), findsOneWidget);

    // Finish model download & synthesis -> Cached Model refreshes to 61.0 MB.
    ensureCompleter.complete(_sampleKittenPaths);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(audioPlayer.playCalls, 1);
    expect(find.text('61.0 MB'), findsOneWidget);
    expect(find.text('Clear Voice Cache'), findsOneWidget);
    expect(find.text('Stop'), findsOneWidget);

    // Tapping Stop halts playback and restores button label to Test Voice.
    await tester.tap(testVoiceBtn);
    await tester.pumpAndSettle();
    expect(audioPlayer.stopCalls, greaterThanOrEqualTo(1));
    expect(find.text('Test Voice'), findsOneWidget);

    audioPlayer.completePlayback();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'P6-2: Opening Filter sheet on 800x360 landscape viewport at TextScaler.linear(1.5) renders without overflow',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 360);
    tester.view.devicePixelRatio = 1.0;
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    final repo = _buildBasicRepo();
    final controller = TaxonomyController(repository: repo);
    addTearDown(controller.dispose);

    await tester.pumpWidget(NcbiTaxonomyApp(controller: controller));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const ValueKey('mobile_appbar_filter_button')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    final headerFinder = find.text('Taxonomy & Search Filters');
    expect(headerFinder, findsOneWidget);
    expect(
      MediaQuery.textScalerOf(tester.element(headerFinder)).scale(10.0),
      closeTo(15.0, 0.01),
    );

    final scientificSegment = find.text('Scientific');
    await tester.ensureVisible(scientificSegment);
    await tester.pumpAndSettle();
    await tester.tap(scientificSegment);
    await tester.pumpAndSettle();
    expect(controller.filter, NameFilter.scientific);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'P6-3: Desktop search popover dismisses on Ctrl+1, preserves focus on Remove bookmark, resets scroll on query refinement, and virtualizes 40 results',
      (WidgetTester tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final nodesLines = <String>[
      '1\t|\t1\t|\tno rank\t|\t\t|\t8\t|',
      '9606\t|\t1\t|\tspecies\t|\t\t|\t0\t|',
    ];
    final namesLines = <String>[
      '1\t|\troot\t|\t\t|\tscientific name\t|',
      '9606\t|\tHomo sapiens\t|\t\t|\tscientific name\t|',
    ];
    for (var i = 10; i < 55; i++) {
      nodesLines.add('$i\t|\t1\t|\tspecies\t|\t\t|\t0\t|');
      namesLines.add('$i\t|\tHomo species_$i\t|\t\t|\tscientific name\t|');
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

    controller.revealTaxon(9606, clearSearch: false);
    controller.toggleBookmark(controller.nodeCache[9606]!);
    controller.selectTaxon(1);
    await tester.pumpAndSettle();

    final searchField = find.byKey(const ValueKey('desktop_search_field'));
    final popover = find.byKey(const ValueKey('desktop_search_popover'));

    // Focus search field -> popover opens.
    await tester.tap(searchField);
    await tester.pumpAndSettle();
    expect(popover, findsOneWidget);

    // 1) Pressing Ctrl+1 focuses the tree and dismisses the search popover.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.digit1);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(popover, findsNothing);

    // 2) Re-open popover and click Remove bookmark -> searchFocusNode keeps focus.
    await tester.tap(searchField);
    await tester.pumpAndSettle();
    expect(popover, findsOneWidget);
    final searchWidget = tester.widget<TextField>(searchField);
    expect(searchWidget.focusNode!.hasFocus, isTrue);

    final removeBookmarkBtn = find.descendant(
      of: popover,
      matching: find.byTooltip('Remove bookmark'),
    );
    expect(removeBookmarkBtn, findsOneWidget);
    await tester.tap(removeBookmarkBtn);
    await tester.pumpAndSettle();
    expect(controller.bookmarks, isEmpty);
    expect(searchWidget.focusNode!.hasFocus, isTrue);
    expect(popover, findsOneWidget);

    // 3) 40 search results build < 20 row widgets concurrently via virtualization.
    await tester.enterText(searchField, 'Homo');
    await tester.pump(const Duration(milliseconds: 220));
    await tester.pumpAndSettle();
    expect(controller.searchResults.length, 40);

    final builtResultTiles = find.descendant(
      of: popover,
      matching: find.byType(ListTile),
    );
    expect(builtResultTiles.evaluate().length, greaterThan(0));
    expect(builtResultTiles.evaluate().length, lessThan(20));

    // 4) Scroll results down, then refine query -> scroll offset resets to 0.
    final resultsScrollable =
        find.descendant(of: popover, matching: find.byType(Scrollable)).first;
    await tester.drag(resultsScrollable, const Offset(0, -450));
    await tester.pumpAndSettle();
    expect(
      tester.state<ScrollableState>(resultsScrollable).position.pixels,
      greaterThan(150),
    );

    await tester.enterText(searchField, 'Homo species_1');
    await tester.pump(const Duration(milliseconds: 220));
    await tester.pumpAndSettle();
    expect(
      tester.state<ScrollableState>(resultsScrollable).position.pixels,
      0.0,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'P6-4: Inspector keeps active child filter visible when filter toggle drops children <= 25, resets lineage scroll on taxon change, and scrolls on PageDown after clicking SelectableText',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final nodesLines = <String>[
      '1\t|\t1\t|\tno rank\t|\t\t|\t8\t|',
      '500\t|\t1\t|\tgenus\t|\t\t|\t0\t|',
    ];
    final namesLines = <String>[
      '1\t|\troot\t|\t\t|\tscientific name\t|',
      '500\t|\tBacillus\t|\t\t|\tscientific name\t|',
    ];

    // Deep lineage chain 1 -> 2 -> ... -> 14 plus sibling 15 under parent 13.
    for (var i = 2; i <= 14; i++) {
      nodesLines.add('$i\t|\t${i - 1}\t|\tclade\t|\t\t|\t0\t|');
      namesLines.add(
        '$i\t|\tLongPhylogeneticLineageCladeName_$i\t|\t\t|\tscientific name\t|',
      );
    }
    nodesLines.add('15\t|\t13\t|\tspecies\t|\t\t|\t0\t|');
    namesLines.add(
      '15\t|\tLongPhylogeneticSiblingSpecies_15\t|\t\t|\tscientific name\t|',
    );

    // 15 valid species (<= 25) + 30 non-specific 'sp.' taxa (= 45 total > 25).
    for (var i = 0; i < 15; i++) {
      final id = 600 + i;
      nodesLines.add('$id\t|\t500\t|\tspecies\t|\t\t|\t0\t|');
      namesLines.add('$id\t|\tBacillus valid_$i\t|\t\t|\tscientific name\t|');
    }
    for (var i = 0; i < 30; i++) {
      final id = 700 + i;
      nodesLines.add('$id\t|\t500\t|\tspecies\t|\t\t|\t0\t|');
      namesLines.add('$id\t|\tBacillus sp. $i\t|\t\t|\tscientific name\t|');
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

    // 1) Show all 45 children (> 25), filter to "xyz", then toggle Hide non-specific
    // ON so allChildren.length drops to 15 (<= 25): filter TextField stays visible!
    controller.setHideNonSpecific(false);
    controller.selectTaxon(500);
    await tester.pumpAndSettle();

    final childFilterField =
        find.byKey(const ValueKey('inspector_child_filter_field'));
    expect(childFilterField, findsOneWidget);

    await tester.enterText(childFilterField, 'xyz');
    await tester.pumpAndSettle();
    expect(find.text('No children match "xyz".'), findsOneWidget);

    await tester.tap(find.text('Hide non-specific'));
    await tester.pumpAndSettle();
    expect(controller.hideNonSpecific, isTrue);
    expect(controller.selectedDetails!.children.length, 15);
    expect(childFilterField, findsOneWidget);

    await tester.tap(find.byTooltip('Clear filter'));
    await tester.pumpAndSettle();
    expect(find.text('No children match "xyz".'), findsNothing);
    expect(find.text('Bacillus valid_0'), findsOneWidget);

    // 2) Scroll lineage strip horizontally on taxon 14, then switch to taxon 15 ->
    // lineage strip resets to offset 0.
    controller.selectTaxon(14);
    await tester.pumpAndSettle();

    final lineageStripFinder =
        find.byKey(const ValueKey('inspector_lineage_strip'));
    final lineageStrip =
        tester.widget<SingleChildScrollView>(lineageStripFinder);
    expect(lineageStrip.controller!.position.maxScrollExtent, greaterThan(0));
    lineageStrip.controller!.jumpTo(140);
    await tester.pump();
    expect(lineageStrip.controller!.offset, greaterThan(50));

    controller.selectTaxon(15);
    await tester.pumpAndSettle();
    expect(lineageStrip.controller!.offset, 0.0);

    // 3) Clicking scientific name SelectableText still allows PageDown to scroll
    // the inspector vertically.
    controller.setHideNonSpecific(false);
    controller.selectTaxon(500);
    await tester.pumpAndSettle();

    final inspectorVerticalScrollable = find
        .descendant(
          of: find.byType(TaxonInspectorView),
          matching: find.byWidgetPredicate(
            (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
          ),
        )
        .first;
    expect(
      tester.state<ScrollableState>(inspectorVerticalScrollable).position.pixels,
      0.0,
    );

    final headerScientificName = find
        .descendant(
          of: find.byType(TaxonInspectorView),
          matching: find.widgetWithText(SelectableText, 'Bacillus'),
        )
        .first;
    await tester.tap(headerScientificName);
    await tester.pumpAndSettle();

    await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
    await tester.pumpAndSettle();
    expect(
      tester.state<ScrollableState>(inspectorVerticalScrollable).position.pixels,
      greaterThan(100),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'P6-5: Taxon with 3,000 children at width 800 scrolls cleanly to 3,000th child on End key without building intermediate rows',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final nodesLines = <String>[
      '1\t|\t1\t|\tno rank\t|\t\t|\t8\t|',
      '500\t|\t1\t|\tgenus\t|\t\t|\t0\t|',
    ];
    final namesLines = <String>[
      '1\t|\troot\t|\t\t|\tscientific name\t|',
      '500\t|\tMegaGenus\t|\t\t|\tscientific name\t|',
    ];
    for (var i = 1; i <= 3000; i++) {
      final id = 1000 + i;
      final padded = i.toString().padLeft(4, '0');
      nodesLines.add('$id\t|\t500\t|\tspecies\t|\t\t|\t0\t|');
      namesLines.add(
        '$id\t|\tMegaSpecies_$padded\t|\t\t|\tscientific name\t|',
      );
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

    controller.selectTaxon(500);
    await tester.pumpAndSettle();
    expect(find.text('MegaSpecies_0001'), findsOneWidget);

    final inspectorTiles = find.descendant(
      of: find.byType(TaxonInspectorView),
      matching: find.byType(ListTile),
    );
    expect(inspectorTiles.evaluate().length, lessThan(25));

    // Focus the inspector pane and press End to jump across all 3,000 children.
    await tester.tap(find.text('Direct Children (3000)'));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.end);
    await tester.pumpAndSettle();

    expect(find.text('MegaSpecies_3000'), findsOneWidget);
    expect(find.text('MegaSpecies_1500'), findsNothing);
    expect(inspectorTiles.evaluate().length, lessThan(25));
    expect(tester.takeException(), isNull);
  });
}
