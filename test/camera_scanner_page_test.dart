import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ncbi_taxonomy_explorer/data/taxonomy_database.dart';
import 'package:ncbi_taxonomy_explorer/main.dart';
import 'package:ncbi_taxonomy_explorer/scanner/ocr_models.dart';
import 'package:ncbi_taxonomy_explorer/services/android_platform_bridge.dart';
import 'package:ncbi_taxonomy_explorer/services/android_scanner_bridge.dart';
import 'package:ncbi_taxonomy_explorer/services/taxon_speech_service.dart';
import 'package:ncbi_taxonomy_explorer/state/taxonomy_controller.dart';
import 'package:ncbi_taxonomy_explorer/widgets/camera_scanner_page.dart';

class _FakeOcrSource implements LiveOcrSource {
  _FakeOcrSource({
    this.initialPermission = CameraPermissionState.granted,
    this.permissionAfterRequest = CameraPermissionState.granted,
  });

  CameraPermissionState initialPermission;
  CameraPermissionState permissionAfterRequest;

  final StreamController<OcrFrame> frameController =
      StreamController<OcrFrame>.broadcast();

  bool torchEnabled = false;
  bool paused = false;
  int requestPermissionCalls = 0;
  int openAppSettingsCalls = 0;
  final List<Offset> focusPoints = [];
  final List<double> zoomRatios = [];

  @override
  Stream<OcrFrame> get frames => frameController.stream;

  @override
  Future<CameraPermissionState> checkPermission() async => initialPermission;

  @override
  Future<CameraPermissionState> requestPermission() async {
    requestPermissionCalls++;
    initialPermission = permissionAfterRequest;
    return permissionAfterRequest;
  }

  @override
  Future<bool> openAppSettings() async {
    openAppSettingsCalls++;
    return true;
  }

  @override
  Future<bool> setTorch(bool enabled) async {
    torchEnabled = enabled;
    return enabled;
  }

  @override
  Future<void> setPaused(bool paused) async {
    this.paused = paused;
  }

  @override
  Future<void> focusAt(double normalizedX, double normalizedY) async {
    focusPoints.add(Offset(normalizedX, normalizedY));
  }

  @override
  Future<void> setZoomRatio(double ratio) async {
    zoomRatios.add(ratio);
  }

  @override
  Widget buildPreviewWidget({Key? key}) {
    return ColoredBox(
      key: key,
      color: const Color(0xFF101820),
    );
  }

  Future<void> dispose() async {
    await frameController.close();
  }
}

class _NoopSpeechService extends ChangeNotifier implements TaxonSpeechService {
  @override
  String? get activeScientificName => null;

  @override
  bool get isPreparing => false;

  @override
  bool get isSpeaking => false;

  @override
  double? get preparationProgress => null;

  @override
  String? get statusMessage => null;

  @override
  String? get lastError => null;

  @override
  Future<bool> speakScientificName(String scientificName) async => true;

  @override
  Future<void> stop() async {}
}

TaxonomyRepository _buildScannerTestRepo() {
  final nodesLines = <String>[
    '1\t|\t1\t|\tno rank\t|\t\t|\t8\t|',
    '2759\t|\t1\t|\tsuperkingdom\t|\t\t|\t0\t|',
    '33208\t|\t2759\t|\tkingdom\t|\t\t|\t0\t|',
    '33090\t|\t2759\t|\tkingdom\t|\t\t|\t0\t|',
    '7711\t|\t33208\t|\tphylum\t|\t\t|\t0\t|',
    '40674\t|\t7711\t|\tclass\t|\t\t|\t0\t|',
    '9605\t|\t40674\t|\tgenus\t|\t\t|\t0\t|',
    '9606\t|\t9605\t|\tspecies\t|\t\t|\t0\t|',
    '9688\t|\t40674\t|\tgenus\t|\t\t|\t0\t|',
    '9689\t|\t9688\t|\tspecies\t|\t\t|\t0\t|',
    '2\t|\t1\t|\tsuperkingdom\t|\t\t|\t0\t|',
    '561\t|\t2\t|\tgenus\t|\t\t|\t0\t|',
    '562\t|\t561\t|\tspecies\t|\t\t|\t0\t|',
    // Homonyms for Ficus (plant & sea snail)
    '3493\t|\t33090\t|\tgenus\t|\t\t|\t0\t|',
    '329894\t|\t33208\t|\tgenus\t|\t\t|\t0\t|',
    // Trap genera matching common English words
    '6657\t|\t33208\t|\tgenus\t|\t\t|\t0\t|',
    '52198\t|\t33090\t|\tgenus\t|\t\t|\t0\t|',
  ];
  final namesLines = <String>[
    '1\t|\troot\t|\t\t|\tscientific name\t|',
    '2759\t|\tEukaryota\t|\t\t|\tscientific name\t|',
    '33208\t|\tMetazoa\t|\t\t|\tscientific name\t|',
    '33090\t|\tViridiplantae\t|\t\t|\tscientific name\t|',
    '7711\t|\tChordata\t|\t\t|\tscientific name\t|',
    '40674\t|\tMammalia\t|\t\t|\tscientific name\t|',
    '9605\t|\tHomo\t|\t\t|\tscientific name\t|',
    '9606\t|\tHomo sapiens\t|\t\t|\tscientific name\t|',
    '9606\t|\thuman\t|\t\t|\tgenbank common name\t|',
    '9688\t|\tPanthera\t|\t\t|\tscientific name\t|',
    '9689\t|\tPanthera leo\t|\t\t|\tscientific name\t|',
    '9689\t|\tlion\t|\t\t|\tgenbank common name\t|',
    '2\t|\tBacteria\t|\t\t|\tscientific name\t|',
    '561\t|\tEscherichia\t|\t\t|\tscientific name\t|',
    '562\t|\tEscherichia coli\t|\t\t|\tscientific name\t|',
    '3493\t|\tFicus\t|\t\t|\tscientific name\t|',
    '329894\t|\tFicus\t|\t\t|\tscientific name\t|',
    '6657\t|\tCancer\t|\t\t|\tscientific name\t|',
    '52198\t|\tData\t|\t\t|\tscientific name\t|',
  ];

  final repo = TaxonomyRepository.openInMemory();
  TaxonomyRepository.populateFromLines(
    db: repo.db,
    nodesLines: nodesLines,
    namesLines: namesLines,
  );
  return repo;
}

OcrTextLine _lineFromWords(
  List<String> words, {
  required double top,
  required double bottom,
  double startLeft = 0.05,
}) {
  final tokens = <OcrToken>[];
  var x = startLeft;
  for (final word in words) {
    final width = (word.length * 0.015).clamp(0.03, 0.25);
    tokens.add(
      OcrToken(
        text: word,
        box: NormalizedRect(
          left: x,
          top: top,
          right: (x + width).clamp(0.0, 1.0),
          bottom: bottom,
        ),
      ),
    );
    x = (x + width + 0.015).clamp(0.0, 0.95);
  }
  return OcrTextLine(
    text: words.join(' '),
    box: NormalizedRect(
      left: tokens.first.box.left,
      top: top,
      right: tokens.last.box.right,
      bottom: bottom,
    ),
    tokens: tokens,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(kAndroidPlatformChannel, (_) async => null);
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(kAndroidPlatformChannel, null);
  });

  testWidgets('permission denied flow prompts and transitions to live preview',
      (WidgetTester tester) async {
    final repo = _buildScannerTestRepo();
    final controller = TaxonomyController(repository: repo);
    await controller.init();
    addTearDown(controller.dispose);

    final ocrSource = _FakeOcrSource(
      initialPermission: CameraPermissionState.denied,
      permissionAfterRequest: CameraPermissionState.denied,
    );
    addTearDown(ocrSource.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: CameraScannerPage(
          controller: controller,
          ocrSource: ocrSource,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Allow camera access'), findsOneWidget);
    final grantButton = find.byKey(
      const ValueKey('scanner_grant_permission_button'),
    );
    expect(grantButton, findsOneWidget);

    ocrSource.permissionAfterRequest = CameraPermissionState.granted;
    await tester.tap(grantButton);
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('scanner_preview_view')), findsOneWidget);
    expect(ocrSource.requestPermissionCalls, 2);
  });

  testWidgets(
      'permanently denied permission shows Open App Settings and invokes handler',
      (WidgetTester tester) async {
    final repo = _buildScannerTestRepo();
    final controller = TaxonomyController(repository: repo);
    await controller.init();
    addTearDown(controller.dispose);

    final ocrSource = _FakeOcrSource(
      initialPermission: CameraPermissionState.permanentlyDenied,
    );
    addTearDown(ocrSource.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: CameraScannerPage(
          controller: controller,
          ocrSource: ocrSource,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final settingsButton = find.byKey(
      const ValueKey('scanner_open_settings_button'),
    );
    expect(settingsButton, findsOneWidget);
    await tester.tap(settingsButton);
    await tester.pump();
    expect(ocrSource.openAppSettingsCalls, 1);
  });

  testWidgets(
      'detects multiple Latin names simultaneously, filters trap words, and supports freeze & clear',
      (WidgetTester tester) async {
    final repo = _buildScannerTestRepo();
    final controller = TaxonomyController(repository: repo);
    await controller.init();
    addTearDown(controller.dispose);

    final ocrSource = _FakeOcrSource(
      initialPermission: CameraPermissionState.granted,
    );
    addTearDown(ocrSource.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: CameraScannerPage(
          controller: controller,
          ocrSource: ocrSource,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final lines = <OcrTextLine>[
      _lineFromWords(
        ['May', 'review', 'Data', 'and', 'Cancer', 'research'],
        top: 0.12,
        bottom: 0.16,
      ),
      _lineFromWords(
        ['Compare', 'Homo', 'sapiens', 'with', 'Panthera', 'leo'],
        top: 0.22,
        bottom: 0.27,
      ),
      _lineFromWords(
        ['Also', 'observe', 'Escherichia', 'coli', 'in', 'culture'],
        top: 0.34,
        bottom: 0.39,
      ),
    ];

    ocrSource.frameController.add(
      OcrFrame(
        timestampMs: 1000,
        blocks: [
          OcrTextBlock(
            text: lines.map((l) => l.text).join('\n'),
            box: NormalizedRect(left: 0.05, top: 0.12, right: 0.90, bottom: 0.39),
            lines: lines,
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('scanner_match_9606')), findsOneWidget);
    expect(find.byKey(const ValueKey('scanner_match_9689')), findsOneWidget);
    expect(find.byKey(const ValueKey('scanner_match_562')), findsOneWidget);
    expect(find.byKey(const ValueKey('scanner_box_9606')), findsOneWidget);
    expect(find.byKey(const ValueKey('scanner_box_9689')), findsOneWidget);
    expect(find.byKey(const ValueKey('scanner_box_562')), findsOneWidget);

    // Trap English words must not produce matches.
    expect(find.byKey(const ValueKey('scanner_match_6657')), findsNothing);
    expect(find.byKey(const ValueKey('scanner_match_52198')), findsNothing);

    // Freeze preserves captured items and pauses the source.
    await tester.tap(find.byKey(const ValueKey('scanner_freeze_button')));
    await tester.pumpAndSettle();
    expect(ocrSource.paused, isTrue);
    expect(find.text('Frozen'), findsOneWidget);

    // Clear removes captured matches.
    await tester.tap(find.byKey(const ValueKey('scanner_clear_button')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('scanner_match_9606')), findsNothing);
  });

  testWidgets('homonym bounding box opens disambiguation sheet',
      (WidgetTester tester) async {
    final repo = _buildScannerTestRepo();
    final controller = TaxonomyController(repository: repo);
    await controller.init();
    addTearDown(controller.dispose);

    final ocrSource = _FakeOcrSource(
      initialPermission: CameraPermissionState.granted,
    );
    addTearDown(ocrSource.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: CameraScannerPage(
          controller: controller,
          ocrSource: ocrSource,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final line = _lineFromWords(['Ficus'], top: 0.24, bottom: 0.29);
    final frame = OcrFrame(
      timestampMs: 1000,
      blocks: [
        OcrTextBlock(
          text: 'Ficus',
          box: line.box,
          lines: [line],
        ),
      ],
    );
    // Uninomial Ficus requires 2 hits in hysteresis window.
    ocrSource.frameController.add(frame);
    await tester.pump();
    ocrSource.frameController.add(
      OcrFrame(timestampMs: 1300, blocks: frame.blocks),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('scanner_match_3493')), findsOneWidget);
    expect(find.byKey(const ValueKey('scanner_match_329894')), findsOneWidget);
    expect(find.textContaining('Viridiplantae'), findsOneWidget);
    expect(find.textContaining('Metazoa'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('scanner_box_3493')));
    await tester.pumpAndSettle();
    expect(find.text('Multiple taxa match "Ficus"'), findsOneWidget);
  });

  testWidgets(
      'mobile Android shell shows scanner buttons, launches CameraScannerPage, and navigates to tapped taxon',
      (WidgetTester tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final repo = _buildScannerTestRepo();
      final controller = TaxonomyController(repository: repo);
      final speechService = _NoopSpeechService();
      final ocrSource = _FakeOcrSource(
        initialPermission: CameraPermissionState.granted,
      );
      addTearDown(controller.dispose);
      addTearDown(speechService.dispose);
      addTearDown(ocrSource.dispose);

      await tester.pumpWidget(
        NcbiTaxonomyApp(
          controller: controller,
          speechService: speechService,
          scannerOcrSource: ocrSource,
        ),
      );
      await tester.pumpAndSettle();

      final appBarScannerButton = find.byKey(
        const ValueKey('mobile_appbar_scanner_button'),
      );
      expect(appBarScannerButton, findsOneWidget);

      // Verify search tab also exposes the scanner suffix button when query is empty.
      await tester.tap(find.text('Search'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('mobile_search_scanner_button')),
        findsOneWidget,
      );

      await tester.tap(appBarScannerButton);
      await tester.pumpAndSettle();

      final lines = <OcrTextLine>[
        _lineFromWords(['Homo', 'sapiens'], top: 0.20, bottom: 0.25),
        _lineFromWords(['Panthera', 'leo'], top: 0.30, bottom: 0.35),
      ];
      ocrSource.frameController.add(
        OcrFrame(
          timestampMs: 2000,
          blocks: [
            OcrTextBlock(
              text: lines.map((l) => l.text).join('\n'),
              box: NormalizedRect(left: 0.05, top: 0.20, right: 0.60, bottom: 0.35),
              lines: lines,
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('scanner_match_9689')));
      await tester.pumpAndSettle();

      expect(controller.selectedTaxId, 9689);
      expect(find.byType(CameraScannerPage), findsNothing);
      // Inspector bottom sheet is opened for the selected taxon.
      expect(find.text('Panthera leo'), findsWidgets);
      expect(find.text('lion'), findsWidgets);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('desktop Windows/macOS shell hides mobile camera scanner buttons',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    for (final platform in const [
      TargetPlatform.windows,
      TargetPlatform.macOS,
    ]) {
      debugDefaultTargetPlatformOverride = platform;
      try {
        final repo = _buildScannerTestRepo();
        final controller = TaxonomyController(repository: repo);
        final speechService = _NoopSpeechService();

        await tester.pumpWidget(
          NcbiTaxonomyApp(
            controller: controller,
            speechService: speechService,
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('mobile_appbar_scanner_button')),
          findsNothing,
        );
        await tester.tap(find.text('Search'));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('mobile_search_scanner_button')),
          findsNothing,
        );

        await tester.pumpWidget(const SizedBox.shrink());
        controller.dispose();
        speechService.dispose();
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    }
  });
}
