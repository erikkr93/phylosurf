import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ncbi_taxonomy_explorer/data/taxonomy_database.dart';
import 'package:ncbi_taxonomy_explorer/export/cladogram_export_worker.dart';
import 'package:ncbi_taxonomy_explorer/export/cladogram_models.dart';
import 'package:ncbi_taxonomy_explorer/state/taxonomy_controller.dart';
import 'package:ncbi_taxonomy_explorer/widgets/cladogram_export_dialog.dart';
import 'package:path/path.dart' as p;

TaxonomyRepository _createTestRepo() {
  final repo = TaxonomyRepository.openInMemory();
  TaxonomyRepository.populateFromLines(
    db: repo.db,
    nodesLines: const [
      '1\t|\t1\t|\tno rank\t|\t',
      '40674\t|\t1\t|\tclass\t|\t',
      '9443\t|\t40674\t|\torder\t|\t',
      '9604\t|\t9443\t|\tfamily\t|\t',
      '9527\t|\t9443\t|\tfamily\t|\t',
      '33554\t|\t40674\t|\torder\t|\t',
      '9681\t|\t33554\t|\tfamily\t|\t',
      '9606\t|\t9604\t|\tspecies\t|\t',
      '9999\t|\t9606\t|\tstrain\t|\t',
    ],
    namesLines: const [
      '1\t|\troot\t|\t\t|\tscientific name\t|',
      '40674\t|\tMammalia\t|\t\t|\tscientific name\t|',
      '9443\t|\tPrimates\t|\t\t|\tscientific name\t|',
      '9604\t|\tHominidae\t|\t\t|\tscientific name\t|',
      '9527\t|\tCercopithecidae\t|\t\t|\tscientific name\t|',
      '33554\t|\tCarnivora\t|\t\t|\tscientific name\t|',
      '9681\t|\tFelidae\t|\t\t|\tscientific name\t|',
      '9606\t|\tHomo sapiens\t|\t\t|\tscientific name\t|',
      '9999\t|\tHomo sapiens test strain\t|\t\t|\tscientific name\t|',
    ],
  );
  return repo;
}

void main() {
  testWidgets(
    'CladogramExportDialog renders live preview, zooms centered, and saves PDF',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final repo = _createTestRepo();
      final controller = TaxonomyController(repository: repo);
      addTearDown(controller.dispose);
      await controller.init();

      final rootTaxon = repo.getNode(40674)!;
      final tempDir =
          Directory.systemTemp.createTempSync('phylosurf_dialog_test_');
      addTearDown(() {
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      });

      final targetPdfPath = p.join(tempDir.path, 'exported_cladogram.pdf');
      String? openedPath;
      CladogramPdfExportResult? dialogResult;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () async {
                  dialogResult = await showCladogramExportDialog(
                    context: context,
                    controller: controller,
                    rootTaxon: rootTaxon,
                    pickSavePath: ({
                      required String suggestedName,
                      required String title,
                    }) async {
                      expect(suggestedName, endsWith('.pdf'));
                      return targetPdfPath;
                    },
                    openFile: (path) async {
                      openedPath = path;
                      return true;
                    },
                  );
                },
                child: const Text('Open Export'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open Export'));
      await tester.pumpAndSettle();

      expect(find.text('Export Vector Cladogram (PDF / SVG)'), findsOneWidget);
      expect(find.byKey(const ValueKey('export_preview_canvas')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('export_preview_stats_text')),
        findsOneWidget,
      );

      // Zoom in keeps viewport center fixed and updates percentage badge
      expect(find.text('100%'), findsNWidgets(2));
      await tester.tap(find.byIcon(Icons.zoom_in));
      await tester.pumpAndSettle();
      expect(find.text('135%'), findsOneWidget);

      final iv = tester.widget<InteractiveViewer>(
        find.byKey(const ValueKey('export_preview_interactive_viewer')),
      );
      final matrix = iv.transformationController!.value;
      final box = tester.getSize(
        find.byKey(const ValueKey('export_preview_interactive_viewer')),
      );
      final center = Offset(box.width * 0.5, box.height * 0.5);
      final mapped = MatrixUtils.transformPoint(matrix, center);
      expect(mapped.dx, closeTo(center.dx, 1.0));
      expect(mapped.dy, closeTo(center.dy, 1.0));

      // Switch to Circular layout
      await tester.tap(find.text('Circular'));
      await tester.pumpAndSettle();
      expect(find.text('Open wedge gap'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('export_highlight_clades_switch')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('export_save_svg_button')),
        findsOneWidget,
      );

      // Font size scale slider updates percentage badge and triggers preview update
      expect(find.byKey(const ValueKey('export_font_scale_slider')), findsOneWidget);
      expect(find.text('100%'), findsWidgets);
      final slider = tester.widget<Slider>(
        find.byKey(const ValueKey('export_font_scale_slider')),
      );
      slider.onChanged!(1.30);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('export_font_scale_value_text')))
            .data,
        '130%',
      );

      // Max tips dropdown includes 10,000 and 15,000 tips (max)
      await tester.ensureVisible(
        find.byKey(const ValueKey('export_max_tips_dropdown')),
      );
      await tester.tap(find.byKey(const ValueKey('export_max_tips_dropdown')));
      await tester.pumpAndSettle();
      expect(find.text('10,000 tips'), findsOneWidget);
      expect(find.text('15,000 tips (max)'), findsOneWidget);
      await tester.tap(find.text('15,000 tips (max)').last);
      await tester.pumpAndSettle();

      // Pause and resume live preview
      await tester.tap(find.byKey(const ValueKey('export_live_preview_switch')));
      await tester.pumpAndSettle();
      expect(find.text('Live preview paused'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('export_live_preview_switch')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('export_preview_canvas')), findsOneWidget);

      // Export PDF
      await tester.tap(find.byKey(const ValueKey('export_save_pdf_button')));
      await tester.pumpAndSettle();

      expect(dialogResult, isNotNull);
      expect(dialogResult!.outputPath, targetPdfPath);
      expect(File(targetPdfPath).existsSync(), isTrue);
      expect(File(targetPdfPath).lengthSync(), greaterThan(500));
      expect(openedPath, targetPdfPath);
    },
  );

  testWidgets(
    'CladogramExportDialog exports SVG, blocks Escape while busy, and deduplicates picker calls',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final repo = _createTestRepo();
      final controller = TaxonomyController(repository: repo);
      addTearDown(controller.dispose);
      await controller.init();

      final rootTaxon = repo.getNode(40674)!;
      final tempDir =
          Directory.systemTemp.createTempSync('phylosurf_dialog_svg_');
      addTearDown(() {
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      });

      final targetSvgPath = p.join(tempDir.path, 'exported_cladogram.svg');
      final pickerCompleter = Completer<String?>();
      var pickerCalls = 0;
      CladogramPdfExportResult? dialogResult;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () async {
                  dialogResult = await showCladogramExportDialog(
                    context: context,
                    controller: controller,
                    rootTaxon: rootTaxon,
                    pickSaveSvgPath: ({
                      required String suggestedName,
                      required String title,
                    }) {
                      pickerCalls++;
                      expect(suggestedName, endsWith('.svg'));
                      return pickerCompleter.future;
                    },
                    openFile: (_) async => true,
                  );
                },
                child: const Text('Open Export'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open Export'));
      await tester.pumpAndSettle();

      // Tap Save SVG... and attempt a second tap while picker is in flight.
      await tester.tap(find.byKey(const ValueKey('export_save_svg_button')));
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey('export_save_svg_button')),
        warnIfMissed: false,
      );
      await tester.pump();
      expect(pickerCalls, 1);

      // Escape key must NOT dismiss dialog while picker / export is active.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(find.text('Export Vector Cladogram (PDF / SVG)'), findsOneWidget);

      // Complete picker and verify valid SVG file saved.
      pickerCompleter.complete(targetSvgPath);
      await tester.pumpAndSettle();

      expect(dialogResult, isNotNull);
      expect(dialogResult!.format, CladogramExportFormat.svg);
      expect(dialogResult!.outputPath, targetSvgPath);
      expect(File(targetSvgPath).existsSync(), isTrue);
      expect(File(targetSvgPath).readAsStringSync(), contains('<svg '));
    },
  );

  testWidgets(
    'CladogramExportDialog shows lowest-rank message and disables export on strain with hideSubspecies false',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final repo = _createTestRepo();
      final controller = TaxonomyController(repository: repo);
      addTearDown(controller.dispose);
      await controller.init();
      controller.setHideSubspecies(false);

      final strainTaxon = repo.getNode(9999)!;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () {
                  showCladogramExportDialog(
                    context: context,
                    controller: controller,
                    rootTaxon: strainTaxon,
                  );
                },
                child: const Text('Open Export'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open Export'));
      await tester.pumpAndSettle();

      expect(
        find.textContaining('is already at the lowest exportable taxonomic rank'),
        findsWidgets,
      );
      final pdfButton = tester.widget<FilledButton>(
        find.byKey(const ValueKey('export_save_pdf_button')),
      );
      final svgButton = tester.widget<OutlinedButton>(
        find.byKey(const ValueKey('export_save_svg_button')),
      );
      expect(pdfButton.onPressed, isNull);
      expect(svgButton.onPressed, isNull);
    },
  );
}
