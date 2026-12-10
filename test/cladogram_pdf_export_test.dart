import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ncbi_taxonomy_explorer/data/taxonomy_database.dart';
import 'package:ncbi_taxonomy_explorer/export/cladogram_export_worker.dart';
import 'package:ncbi_taxonomy_explorer/export/cladogram_extractor.dart';
import 'package:ncbi_taxonomy_explorer/export/cladogram_layout.dart';
import 'package:ncbi_taxonomy_explorer/export/cladogram_models.dart';
import 'package:ncbi_taxonomy_explorer/export/cladogram_pdf_renderer.dart';
import 'package:ncbi_taxonomy_explorer/export/cladogram_svg_renderer.dart';
import 'package:ncbi_taxonomy_explorer/export/taxon_typography.dart';
import 'package:path/path.dart' as p;

TaxonomyRepository _buildSampleRepo({String? filePath}) {
  final repo = filePath != null
      ? TaxonomyRepository.openFile(filePath)
      : TaxonomyRepository.openInMemory();

  // Synthetic Mammalia tree covering:
  // - Standard hierarchy: Mammalia -> Euarchontoglires (clade) -> Primates (order)
  //   -> Hominidae (family) -> Homo (genus) -> Homo sapiens (species) -> subspecies
  // - Branching clade: Primates -> Hominidae + Cercopithecidae
  // - Monotypic unranked chain: Mammalia -> Laurasiatheria (clade) -> Carnivora (order)
  //   -> Felidae (family)
  // - Skipped rank: Mammalia -> Monotremata (order) -> Ornithorhynchus (genus, skips family!)
  // - Non-specific taxon: Mammalia -> unclassified Mammalia (no rank)
  const nodesLines = <String>[
    '1\t|\t1\t|\tno rank\t|\t',
    '40674\t|\t1\t|\tclass\t|\t',
    '314146\t|\t40674\t|\tclade\t|\t', // Euarchontoglires (monotypic unranked)
    '9443\t|\t314146\t|\torder\t|\t', // Primates
    '9604\t|\t9443\t|\tfamily\t|\t', // Hominidae
    '9605\t|\t9604\t|\tgenus\t|\t', // Homo
    '9606\t|\t9605\t|\tspecies\t|\t', // Homo sapiens
    '63221\t|\t9606\t|\tsubspecies\t|\t', // Homo sapiens neanderthalensis
    '9527\t|\t9443\t|\tfamily\t|\t', // Cercopithecidae
    '314145\t|\t40674\t|\tclade\t|\t', // Laurasiatheria (monotypic unranked)
    '33554\t|\t314145\t|\torder\t|\t', // Carnivora
    '9681\t|\t33554\t|\tfamily\t|\t', // Felidae
    '9688\t|\t9681\t|\tgenus\t|\t', // Panthera
    '9689\t|\t9688\t|\tspecies\t|\t', // Panthera leo
    '9691\t|\t9688\t|\tspecies\t|\t', // Panthera tigris
    '9255\t|\t40674\t|\torder\t|\t', // Monotremata (skips family!)
    '9257\t|\t9255\t|\tgenus\t|\t', // Ornithorhynchus (genus directly under order)
    '9258\t|\t9257\t|\tspecies\t|\t', // Ornithorhynchus anatinus
    '99999\t|\t40674\t|\tno rank\t|\t', // unclassified Mammalia
  ];

  const namesLines = <String>[
    '1\t|\troot\t|\t\t|\tscientific name\t|',
    '40674\t|\tMammalia\t|\t\t|\tscientific name\t|',
    '40674\t|\tmammals\t|\t\t|\tgenbank common name\t|',
    '314146\t|\tEuarchontoglires\t|\t\t|\tscientific name\t|',
    '9443\t|\tPrimates\t|\t\t|\tscientific name\t|',
    '9604\t|\tHominidae\t|\t\t|\tscientific name\t|',
    '9604\t|\tgreat apes\t|\t\t|\tgenbank common name\t|',
    '9605\t|\tHomo\t|\t\t|\tscientific name\t|',
    '9606\t|\tHomo sapiens\t|\t\t|\tscientific name\t|',
    '9606\t|\thuman\t|\t\t|\tgenbank common name\t|',
    '63221\t|\tHomo sapiens neanderthalensis\t|\t\t|\tscientific name\t|',
    '9527\t|\tCercopithecidae\t|\t\t|\tscientific name\t|',
    '314145\t|\tLaurasiatheria\t|\t\t|\tscientific name\t|',
    '33554\t|\tCarnivora\t|\t\t|\tscientific name\t|',
    '9681\t|\tFelidae\t|\t\t|\tscientific name\t|',
    '9681\t|\tcats\t|\t\t|\tgenbank common name\t|',
    '9688\t|\tPanthera\t|\t\t|\tscientific name\t|',
    '9689\t|\tPanthera leo\t|\t\t|\tscientific name\t|',
    '9691\t|\tPanthera tigris\t|\t\t|\tscientific name\t|',
    '9255\t|\tMonotremata\t|\t\t|\tscientific name\t|',
    '9257\t|\tOrnithorhynchus\t|\t\t|\tscientific name\t|',
    '9258\t|\tOrnithorhynchus anatinus\t|\t\t|\tscientific name\t|',
    '99999\t|\tunclassified Mammalia\t|\t\t|\tscientific name\t|',
  ];

  TaxonomyRepository.populateFromLines(
    db: repo.db,
    nodesLines: nodesLines,
    namesLines: namesLines,
  );
  return repo;
}

List<CladogramTreeNode> _collectLeaves(CladogramTreeNode root) {
  final out = <CladogramTreeNode>[];
  void walk(CladogramTreeNode n) {
    if (n.isLeaf) {
      out.add(n);
      return;
    }
    for (final c in n.children) {
      walk(c);
    }
  }

  walk(root);
  return out;
}

List<int> _collectAllIds(CladogramTreeNode root) {
  final out = <int>[];
  void walk(CladogramTreeNode n) {
    out.add(n.taxId);
    for (final c in n.children) {
      walk(c);
    }
  }

  walk(root);
  return out;
}

void main() {
  group('CladogramExtractor', () {
    test('extracts to target rank and stops at last node above skipped rank', () {
      final repo = _buildSampleRepo();
      addTearDown(repo.close);

      final result = CladogramExtractor.extract(
        repository: repo,
        config: const CladogramExportConfig(
          rootTaxId: 40674,
          targetRank: 'family',
          hideNonSpecific: true,
          collapseMonotypicUnranked: true,
        ),
      );

      final leaves = _collectLeaves(result.root);
      final leafNames = leaves.map((n) => n.scientificName).toSet();

      // Standard families reached cleanly, never descending into Homo/Panthera.
      expect(leafNames, containsAll(['Hominidae', 'Cercopithecidae', 'Felidae']));
      expect(leafNames, isNot(contains('Homo')));
      expect(leafNames, isNot(contains('Panthera')));

      // Skipped rank: Monotremata -> Ornithorhynchus (genus) skips family,
      // so Ornithorhynchus is excluded and Monotremata ends above target.
      expect(leafNames, contains('Monotremata'));
      expect(leafNames, isNot(contains('Ornithorhynchus')));
      final monotremata = leaves.firstWhere((n) => n.taxId == 9255);
      expect(monotremata.endedAboveTarget, isTrue);
      expect(result.skippedRankLeafCount, 1);

      // Non-specific taxon hidden.
      final allIds = _collectAllIds(result.root);
      expect(allIds, isNot(contains(99999)));

      // Single-child unranked clades (Euarchontoglires, Laurasiatheria) collapsed.
      expect(allIds, isNot(contains(314146)));
      expect(allIds, isNot(contains(314145)));
      expect(allIds, containsAll([9443, 33554]));
    });

    test('preserves unranked clades when collapseMonotypicUnranked is false', () {
      final repo = _buildSampleRepo();
      addTearDown(repo.close);

      final result = CladogramExtractor.extract(
        repository: repo,
        config: const CladogramExportConfig(
          rootTaxId: 40674,
          targetRank: 'family',
          collapseMonotypicUnranked: false,
        ),
      );

      final allIds = _collectAllIds(result.root);
      expect(allIds, containsAll([314146, 314145]));
    });

    test('fetches common names and ladderizes clades by size', () {
      final repo = _buildSampleRepo();
      addTearDown(repo.close);

      final result = CladogramExtractor.extract(
        repository: repo,
        config: const CladogramExportConfig(
          rootTaxId: 40674,
          targetRank: 'species',
          collapseMonotypicUnranked: true,
          ladderize: true,
          showCommonNames: true,
        ),
      );

      final leaves = _collectLeaves(result.root);
      final human = leaves.firstWhere((n) => n.taxId == 9606);
      expect(human.commonName, 'human');

      // Subspecies excluded because target is species (and hideSubspecies=true).
      expect(_collectAllIds(result.root), isNot(contains(63221)));

      // Ladderize puts largest orders (Primates=2 tips, Carnivora=2 tips)
      // before Monotremata (1 tip).
      expect(result.root.children.last.taxId, 9255);
    });
  });

  group('CladogramLayoutEngine & CladogramPdfRenderer', () {
    test('computes conventional and circular scenes and renders valid vector PDFs', () async {
      final repo = _buildSampleRepo();
      addTearDown(repo.close);

      final extraction = CladogramExtractor.extract(
        repository: repo,
        config: const CladogramExportConfig(
          rootTaxId: 40674,
          targetRank: 'species',
          showCommonNames: true,
        ),
      );

      for (final layoutType in CladogramLayoutType.values) {
        for (final branchStyle in CladogramBranchStyle.values) {
          final config = CladogramExportConfig(
            rootTaxId: 40674,
            targetRank: 'species',
            layoutType: layoutType,
            branchStyle: branchStyle,
            colorScheme: CladogramColorScheme.cladeColors,
            showCommonNames: true,
            showRankTags: true,
            showTaxIds: true,
            pagePreset: layoutType == CladogramLayoutType.circular
                ? CladogramPagePreset.a4
                : CladogramPagePreset.autoFit,
          );

          final scene = CladogramLayoutEngine.compute(
            extraction: extraction,
            config: config,
          );

          expect(scene.widthPt, greaterThan(100));
          expect(scene.heightPt, greaterThan(100));
          expect(scene.segments, isNotEmpty);
          expect(scene.labels, isNotEmpty);

          if (layoutType == CladogramLayoutType.circular) {
            // Every circular tip label must be right-side-up ([-pi/2, pi/2]).
            for (final label in scene.labels.where((l) => l.isLeaf)) {
              expect(
                label.angleRad.abs(),
                lessThanOrEqualTo(math.pi * 0.5 + 1e-4),
              );
            }
          }

          // Species names must be italicized; suprageneric names upright.
          final humanLabel = scene.labels.firstWhere(
            (l) => l.text.startsWith('Homo sapiens'),
          );
          expect(humanLabel.italic, isTrue);

          final pdfBytes = await CladogramPdfRenderer.renderToBytes(
            scene,
            allowSystemFonts: false,
          );
          expect(pdfBytes.length, greaterThan(500));
          final header = ascii.decode(pdfBytes.sublist(0, 8), allowInvalid: true);
          expect(header, startsWith('%PDF-1.'));
          final tail = ascii.decode(
            pdfBytes.sublist(math.max(0, pdfBytes.length - 32)),
            allowInvalid: true,
          );
          expect(tail, contains('%%EOF'));
        }
      }
    });

    test(
      'places final-rank forks near perimeter and internal labels along incoming branches',
      () {
        final repo = _buildSampleRepo();
        addTearDown(repo.close);

        // Extract Mammalia -> species (asymmetric depth:
        // Monotremata -> Ornithorhynchus -> species has depth 3,
        // while Primates -> Hominidae -> Homo -> species has depth 4).
        final extraction = CladogramExtractor.extract(
          repository: repo,
          config: const CladogramExportConfig(
            rootTaxId: 40674,
            targetRank: 'species',
            collapseMonotypicUnranked: true,
          ),
        );

        // 1. Circular layout verification
        final circularScene = CladogramLayoutEngine.compute(
          extraction: extraction,
          config: const CladogramExportConfig(
            rootTaxId: 40674,
            targetRank: 'species',
            layoutType: CladogramLayoutType.circular,
            branchStyle: CladogramBranchStyle.orthogonal,
            alignTips: true,
            internalLabelMode: InternalLabelMode.all,
          ),
        );

        // Find center from circular arcs and outer leaf radius.
        final leafDots = circularScene.dots.where((d) => d.isLeaf).toList();
        expect(leafDots, isNotEmpty);
        final arcs = circularScene.segments
            .where((s) => s.kind == CladogramSegmentKind.arc)
            .toList();
        expect(arcs, isNotEmpty);
        final cx = arcs.first.centerX;
        final cy = arcs.first.centerY;
        final leafRadius = math.sqrt(
          math.pow(leafDots.first.x - cx, 2) +
              math.pow(leafDots.first.y - cy, 2),
        );

        // All circular arcs for final-rank forks (e.g. Panthera, which has 2
        // species leaves) must sit near the perimeter (~86% of leafRadius),
        // never bunched near the center.
        final maxArcRadiusRatio =
            arcs.map((a) => a.radius / leafRadius).reduce(math.max);
        expect(maxArcRadiusRatio, closeTo(0.86, 0.02));

        // Internal labels (e.g. Panthera, Primates) must sit INSIDE the leaf
        // ring along their incoming branch (radius < 0.86 * leafRadius), never
        // beyond the branching point on top of child spokes.
        final internalCircularLabels =
            circularScene.labels.where((l) => !l.isLeaf).toList();
        expect(internalCircularLabels, isNotEmpty);
        for (final label in internalCircularLabels) {
          final r = math.sqrt(
            math.pow(label.x - cx, 2) + math.pow(label.y - cy, 2),
          );
          expect(r, lessThan(leafRadius * 0.86 + 2.0));
        }

        // 2. Conventional layout verification
        final convScene = CladogramLayoutEngine.compute(
          extraction: extraction,
          config: const CladogramExportConfig(
            rootTaxId: 40674,
            targetRank: 'species',
            layoutType: CladogramLayoutType.conventional,
            branchStyle: CladogramBranchStyle.orthogonal,
            alignTips: true,
            internalLabelMode: InternalLabelMode.all,
          ),
        );

        final convRootX = convScene.dots
            .where((d) => !d.isLeaf)
            .map((d) => d.x)
            .reduce(math.min);
        final convLeafX = convScene.dots.firstWhere((d) => d.isLeaf).x;
        final treeSpanX = convLeafX - convRootX;

        // Every final-rank parent fork (max non-leaf dot X) should be at ~86%.
        final maxInternalX = convScene.dots
            .where((d) => !d.isLeaf)
            .map((d) => (d.x - convRootX) / treeSpanX)
            .reduce(math.max);
        expect(maxInternalX, closeTo(0.86, 0.02));
      },
    );

    test(
      'aligns identical taxonomic ranks to the exact same height and prevents overlapping annotations',
      () async {
        final repo = TaxonomyRepository.openInMemory();
        addTearDown(repo.close);

        // Synthetic Enterobacteriaceae-like family with:
        // - Genus A (Enterobacter): has species group -> clade -> species (deep)
        // - Genus B (Citrobacter): has direct species only (shallow)
        // - 18 tightly packed 1-species and 2-species genera to stress-test
        //   internal annotation overlap prevention.
        final nodes = <String>[
          '1\t|\t1\t|\tno rank\t|\t',
          '543\t|\t1\t|\tfamily\t|\t', // Enterobacteriaceae
          '547\t|\t543\t|\tgenus\t|\t', // Enterobacter
          '354276\t|\t547\t|\tspecies group\t|\t', // E. cloacae complex
          '354277\t|\t354276\t|\tclade\t|\t', // clade K
          '550\t|\t354277\t|\tspecies\t|\t', // Enterobacter cloacae
          '551\t|\t354277\t|\tspecies\t|\t', // Enterobacter hormaechei
          '552\t|\t547\t|\tspecies\t|\t', // Enterobacter bugandensis
          '544\t|\t543\t|\tgenus\t|\t', // Citrobacter (direct to species!)
          '545\t|\t544\t|\tspecies\t|\t', // Citrobacter freundii
          '546\t|\t544\t|\tspecies\t|\t', // Citrobacter koseri
          '548\t|\t544\t|\tspecies\t|\t', // Citrobacter braakii
        ];
        final names = <String>[
          '1\t|\troot\t|\t\t|\tscientific name\t|',
          '543\t|\tEnterobacteriaceae\t|\t\t|\tscientific name\t|',
          '547\t|\tEnterobacter\t|\t\t|\tscientific name\t|',
          '354276\t|\tEnterobacter cloacae complex\t|\t\t|\tscientific name\t|',
          '354277\t|\tEnterobacter cloacae complex clade K\t|\t\t|\tscientific name\t|',
          '550\t|\tEnterobacter cloacae\t|\t\t|\tscientific name\t|',
          '551\t|\tEnterobacter hormaechei\t|\t\t|\tscientific name\t|',
          '552\t|\tEnterobacter bugandensis\t|\t\t|\tscientific name\t|',
          '544\t|\tCitrobacter\t|\t\t|\tscientific name\t|',
          '545\t|\tCitrobacter freundii\t|\t\t|\tscientific name\t|',
          '546\t|\tCitrobacter koseri\t|\t\t|\tscientific name\t|',
          '548\t|\tCitrobacter braakii\t|\t\t|\tscientific name\t|',
        ];

        var nextId = 1000;
        for (var i = 0; i < 18; i++) {
          final genusId = nextId++;
          nodes.add('$genusId\t|\t543\t|\tgenus\t|\t');
          names.add('$genusId\t|\tTightgenus${i.toString().padLeft(2, '0')}\t|\t\t|\tscientific name\t|');
          final spCount = (i % 2 == 0) ? 1 : 2;
          for (var j = 0; j < spCount; j++) {
            final spId = nextId++;
            nodes.add('$spId\t|\t$genusId\t|\tspecies\t|\t');
            names.add('$spId\t|\tTightgenus${i.toString().padLeft(2, '0')} sp$j\t|\t\t|\tscientific name\t|');
          }
        }

        TaxonomyRepository.populateFromLines(
          db: repo.db,
          nodesLines: nodes,
          namesLines: names,
        );

        final extraction = CladogramExtractor.extract(
          repository: repo,
          config: const CladogramExportConfig(
            rootTaxId: 543,
            targetRank: 'species',
          ),
        );

        // Circular mode: verify every genus arc sits on the EXACT same radius
        // (Enterobacter and Citrobacter share the genus ring even though
        // Enterobacter has species group + clade underneath!).
        final circular = CladogramLayoutEngine.compute(
          extraction: extraction,
          config: const CladogramExportConfig(
            rootTaxId: 543,
            targetRank: 'species',
            layoutType: CladogramLayoutType.circular,
            pagePreset: CladogramPagePreset.a4,
            internalLabelMode: InternalLabelMode.all,
          ),
        );

        final arcs = circular.segments
            .where((s) => s.kind == CladogramSegmentKind.arc)
            .toList();
        final distinctRadii = <double>[];
        for (final a in arcs) {
          if (!distinctRadii.any((r) => (r - a.radius).abs() < 0.05)) {
            distinctRadii.add(a.radius);
          }
        }
        distinctRadii.sort();
        // Expect 3 distinct arc rings:
        // 1. Open central root hub ring (~12% of treeRadius)
        // 2. Genus ring (shared by Enterobacter, Citrobacter, and all 9 two-species Tightgenus!)
        // 3. Clade K ring (between species group and species)
        expect(distinctRadii.length, 3);
        final genusRingRadius = distinctRadii[1];
        final genusArcCount =
            arcs.where((a) => (a.radius - genusRingRadius).abs() < 0.05).length;
        // Enterobacter + Citrobacter + 9 two-species Tightgenus = 11 genus arcs
        expect(genusArcCount, 11);

        // Open central root hub ring sits at ~12% of outer leaf radius.
        final leafDot = circular.dots.firstWhere((d) => d.isLeaf);
        final cx = arcs.first.centerX;
        final cy = arcs.first.centerY;
        final leafR = math.sqrt(
          math.pow(leafDot.x - cx, 2) + math.pow(leafDot.y - cy, 2),
        );
        expect(distinctRadii.first / leafR, closeTo(0.12, 0.02));

        // Sector wedges emitted only for polytypic top-level genera (11 total).
        expect(circular.sectorWedges.length, 11);

        // Both polytypic (odd indices) and single-child (even indices) genera
        // receive haloed internal labels via staggered collision-free placement
        // with zero pairwise OBB overlaps.
        final internalLabels =
            circular.labels.where((l) => !l.isLeaf && l.priority == 2).toList();
        expect(internalLabels, isNotEmpty);
        expect(
          internalLabels.any((l) => l.text.startsWith('Tightgenus01')),
          isTrue,
        );
        expect(
          internalLabels.any((l) => l.text.startsWith('Tightgenus00')),
          isTrue,
          reason:
              'Expected Tightgenus00 in ${internalLabels.map((l) => "${l.text}@${l.fontSize.toStringAsFixed(1)}").toList()}',
        );
        final expectedFontSize = internalLabels.first.fontSize;
        for (final label in internalLabels) {
          expect(label.haloColorArgb, 0xFFFFFFFF);
          expect(label.haloWidthPt, greaterThan(0));
          expect(label.fontSize, closeTo(expectedFontSize, 1e-4));
        }

        // Dynamic viewport bounds: verify no outer leaf label clips outside page.
        for (final label in circular.labels.where((l) => l.isLeaf)) {
          expect(label.x, greaterThan(0));
          expect(label.x, lessThan(circular.widthPt));
          expect(label.y, greaterThan(circular.headerRuleY));
          expect(label.y, lessThan(circular.footerRuleY));
        }

        // Verify valid SVG export with viewBox, two-pass Illustrator-safe white
        // halos, wedges, and central baseline.
        final svg = CladogramSvgRenderer.renderToSvgString(circular);
        expect(svg, contains('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 '));
        expect(svg, contains('fill="none" stroke="#ffffff"'));
        expect(svg, isNot(contains('paint-order: stroke fill')));
        expect(svg, contains('dominant-baseline="central"'));
        expect(svg, contains('id="clade-wedges"'));
        expect(svg, contains('font-style="italic"'));

        // Verify uncompressed PDF stream resets text rendering mode (`0 Tr`)
        // immediately after stroking white halos (`1 Tr`) so filled internal
        // genus labels always render on top of their halos.
        final rawPdfBytes = await CladogramPdfRenderer.renderToBytes(
          circular,
          allowSystemFonts: false,
          compress: false,
        );
        final rawPdfText = latin1.decode(rawPdfBytes, allowInvalid: true);
        expect(rawPdfText, contains('1 Tr'));
        expect(rawPdfText, contains('0 Tr'));

        bool labelsOverlap(CladogramLabel a, CladogramLabel b) {
          ({
            double cx,
            double cy,
            double hw,
            double hh,
            double ux,
            double uy,
          }) box(CladogramLabel l) {
            final w = l.text.length * l.fontSize * (l.bold ? 0.60 : 0.56);
            final cosA = math.cos(l.angleRad);
            final sinA = math.sin(l.angleRad);
            final lcx = l.alignRight ? -w * 0.5 : w * 0.5;
            return (
              cx: l.x + lcx * cosA,
              cy: l.y + lcx * sinA,
              hw: w * 0.5,
              hh: l.fontSize * 0.5,
              ux: cosA,
              uy: sinA,
            );
          }

          final ba = box(a);
          final bb = box(b);
          final dx = bb.cx - ba.cx;
          final dy = bb.cy - ba.cy;

          bool sep(double ax, double ay) {
            final dist = (dx * ax + dy * ay).abs();
            final pa = ba.hw * (ba.ux * ax + ba.uy * ay).abs() +
                ba.hh * (-ba.uy * ax + ba.ux * ay).abs();
            final pb = bb.hw * (bb.ux * ax + bb.uy * ay).abs() +
                bb.hh * (-bb.uy * ax + bb.ux * ay).abs();
            return dist >= pa + pb;
          }

          if (sep(ba.ux, ba.uy)) return false;
          if (sep(-ba.uy, ba.ux)) return false;
          if (sep(bb.ux, bb.uy)) return false;
          if (sep(-bb.uy, bb.ux)) return false;
          return true;
        }

        for (var i = 0; i < internalLabels.length; i++) {
          for (var j = i + 1; j < internalLabels.length; j++) {
            expect(
              labelsOverlap(internalLabels[i], internalLabels[j]),
              isFalse,
              reason:
                  'Internal labels "${internalLabels[i].text}" and '
                  '"${internalLabels[j].text}" should not overlap',
            );
          }
        }
      },
    );

    test(
      'circular curved cladogram produces zero crossing branches for mixed-depth clades',
      () {
        final repo = TaxonomyRepository.openInMemory();
        addTearDown(repo.close);

        // Mixed-depth Enterobacter clade: direct species BOTH before and after
        // a nested species group (Enterobacter cloacae complex -> clade K -> species).
        TaxonomyRepository.populateFromLines(
          db: repo.db,
          nodesLines: const [
            '1\t|\t1\t|\tno rank\t|\t',
            '543\t|\t1\t|\tfamily\t|\t',
            '547\t|\t543\t|\tgenus\t|\t',
            '552\t|\t547\t|\tspecies\t|\t', // Enterobacter adelaidei (before complex)
            '553\t|\t547\t|\tspecies\t|\t', // Enterobacter bugandensis (before complex)
            '354276\t|\t547\t|\tspecies group\t|\t', // Enterobacter cloacae complex
            '354277\t|\t354276\t|\tclade\t|\t', // clade K
            '550\t|\t354277\t|\tspecies\t|\t', // Enterobacter cloacae
            '551\t|\t354277\t|\tspecies\t|\t', // Enterobacter hormaechei
            '554\t|\t547\t|\tspecies\t|\t', // Enterobacter kobei (after complex)
            '555\t|\t547\t|\tspecies\t|\t', // Enterobacter wuhouensis (after complex)
            '544\t|\t543\t|\tgenus\t|\t',
            '545\t|\t544\t|\tspecies\t|\t',
            '546\t|\t544\t|\tspecies\t|\t',
          ],
          namesLines: const [
            '1\t|\troot\t|\t\t|\tscientific name\t|',
            '543\t|\tEnterobacteriaceae\t|\t\t|\tscientific name\t|',
            '547\t|\tEnterobacter\t|\t\t|\tscientific name\t|',
            '552\t|\tEnterobacter adelaidei\t|\t\t|\tscientific name\t|',
            '553\t|\tEnterobacter bugandensis\t|\t\t|\tscientific name\t|',
            '354276\t|\tEnterobacter cloacae complex\t|\t\t|\tscientific name\t|',
            '354277\t|\tEnterobacter cloacae complex clade K\t|\t\t|\tscientific name\t|',
            '550\t|\tEnterobacter cloacae\t|\t\t|\tscientific name\t|',
            '551\t|\tEnterobacter hormaechei\t|\t\t|\tscientific name\t|',
            '554\t|\tEnterobacter kobei\t|\t\t|\tscientific name\t|',
            '555\t|\tEnterobacter wuhouensis\t|\t\t|\tscientific name\t|',
            '544\t|\tCitrobacter\t|\t\t|\tscientific name\t|',
            '545\t|\tCitrobacter freundii\t|\t\t|\tscientific name\t|',
            '546\t|\tCitrobacter koseri\t|\t\t|\tscientific name\t|',
          ],
        );

        final extraction = CladogramExtractor.extract(
          repository: repo,
          config: const CladogramExportConfig(
            rootTaxId: 543,
            targetRank: 'species',
          ),
        );

        final scene = CladogramLayoutEngine.compute(
          extraction: extraction,
          config: const CladogramExportConfig(
            rootTaxId: 543,
            targetRank: 'species',
            layoutType: CladogramLayoutType.circular,
            branchStyle: CladogramBranchStyle.curved,
          ),
        );

        // Flatten all curved & line branch segments into tiny polyline edges
        // (ignoring arcs) and verify ZERO proper interior crossings.
        final edges = <({double x1, double y1, double x2, double y2, int segIdx})>[];
        for (var idx = 0; idx < scene.segments.length; idx++) {
          final seg = scene.segments[idx];
          if (seg.kind == CladogramSegmentKind.line) {
            edges.add((x1: seg.x1, y1: seg.y1, x2: seg.x2, y2: seg.y2, segIdx: idx));
          } else if (seg.kind == CladogramSegmentKind.cubicBezier) {
            const steps = 16;
            double px = seg.x1;
            double py = seg.y1;
            for (var s = 1; s <= steps; s++) {
              final t = s / steps;
              final mt = 1.0 - t;
              final x = mt * mt * mt * seg.x1 +
                  3 * mt * mt * t * seg.cx1 +
                  3 * mt * t * t * seg.cx2 +
                  t * t * t * seg.x2;
              final y = mt * mt * mt * seg.y1 +
                  3 * mt * mt * t * seg.cy1 +
                  3 * mt * t * t * seg.cy2 +
                  t * t * t * seg.y2;
              edges.add((x1: px, y1: py, x2: x, y2: y, segIdx: idx));
              px = x;
              py = y;
            }
          }
        }

        bool sharesEndpoint(
          ({double x1, double y1, double x2, double y2, int segIdx}) a,
          ({double x1, double y1, double x2, double y2, int segIdx}) b,
        ) {
          bool close(double ax, double ay, double bx, double by) =>
              (ax - bx).abs() < 0.5 && (ay - by).abs() < 0.5;
          return close(a.x1, a.y1, b.x1, b.y1) ||
              close(a.x1, a.y1, b.x2, b.y2) ||
              close(a.x2, a.y2, b.x1, b.y1) ||
              close(a.x2, a.y2, b.x2, b.y2);
        }

        double cross(double ax, double ay, double bx, double by, double cx, double cy) =>
            (bx - ax) * (cy - ay) - (by - ay) * (cx - ax);

        bool properlyIntersects(
          ({double x1, double y1, double x2, double y2, int segIdx}) a,
          ({double x1, double y1, double x2, double y2, int segIdx}) b,
        ) {
          if (a.segIdx == b.segIdx || sharesEndpoint(a, b)) return false;
          final d1 = cross(a.x1, a.y1, a.x2, a.y2, b.x1, b.y1);
          final d2 = cross(a.x1, a.y1, a.x2, a.y2, b.x2, b.y2);
          final d3 = cross(b.x1, b.y1, b.x2, b.y2, a.x1, a.y1);
          final d4 = cross(b.x1, b.y1, b.x2, b.y2, a.x2, a.y2);
          const eps = 1e-4;
          return ((d1 > eps && d2 < -eps) || (d1 < -eps && d2 > eps)) &&
              ((d3 > eps && d4 < -eps) || (d3 < -eps && d4 > eps));
        }

        for (var i = 0; i < edges.length; i++) {
          for (var j = i + 1; j < edges.length; j++) {
            expect(
              properlyIntersects(edges[i], edges[j]),
              isFalse,
              reason: 'Curved branches must not cross (segments ${edges[i].segIdx} and ${edges[j].segIdx})',
            );
          }
        }
      },
    );

    test(
      'keeps shallow single-internal-rank circular curved trees balanced with non-sagging polar curves',
      () {
        final repo = TaxonomyRepository.openInMemory();
        addTearDown(repo.close);

        // Synthetic Pseudomonadota -> Order (1 internal rank: Class) with wide
        // polytypic classes (35 + 33 + 6 orders) and 4 single-order classes.
        final nodes = <String>[
          '1\t|\t1\t|\tno rank\t|\t',
          '1224\t|\t1\t|\tphylum\t|\t', // Pseudomonadota
        ];
        final names = <String>[
          '1\t|\troot\t|\t\t|\tscientific name\t|',
          '1224\t|\tPseudomonadota\t|\t\t|\tscientific name\t|',
        ];
        final classes = <(String, int)>[
          ('Gammaproteobacteria', 35),
          ('Alphaproteobacteria', 33),
          ('Betaproteobacteria', 6),
          ('Acidithiobacillia', 1),
          ('Magnetococcia', 1),
          ('Hydrogenophilia', 1),
          ('Candidatus Mariprofundia', 1),
        ];

        var nextId = 2000;
        for (final (clsName, orderCount) in classes) {
          final clsId = nextId++;
          nodes.add('$clsId\t|\t1224\t|\tclass\t|\t');
          names.add('$clsId\t|\t$clsName\t|\t\t|\tscientific name\t|');
          for (var j = 0; j < orderCount; j++) {
            final ordId = nextId++;
            nodes.add('$ordId\t|\t$clsId\t|\torder\t|\t');
            names.add('$ordId\t|\t${clsName.substring(0, 5)}order${j.toString().padLeft(2, '0')}ales\t|\t\t|\tscientific name\t|');
          }
        }

        TaxonomyRepository.populateFromLines(
          db: repo.db,
          nodesLines: nodes,
          namesLines: names,
        );

        final extraction = CladogramExtractor.extract(
          repository: repo,
          config: const CladogramExportConfig(
            rootTaxId: 1224,
            targetRank: 'order',
          ),
        );

        final scene = CladogramLayoutEngine.compute(
          extraction: extraction,
          config: const CladogramExportConfig(
            rootTaxId: 1224,
            targetRank: 'order',
            layoutType: CladogramLayoutType.circular,
            branchStyle: CladogramBranchStyle.curved,
            internalLabelMode: InternalLabelMode.all,
          ),
        );

        // Locate tree center from the root hub arc and measure class/leaf radii.
        final hubArc = scene.segments.firstWhere(
          (s) => s.kind == CladogramSegmentKind.arc,
        );
        final cx = hubArc.centerX;
        final cy = hubArc.centerY;

        double distFromCenter(double x, double y) =>
            math.sqrt(math.pow(x - cx, 2) + math.pow(y - cy, 2));

        final leafDots = scene.dots.where((d) => d.isLeaf).toList();
        final leafR = distFromCenter(leafDots.first.x, leafDots.first.y);

        final classDots = scene.dots.where((d) => !d.isLeaf).toList();
        expect(classDots.length, 3); // 3 polytypic classes
        for (final dot in classDots) {
          final ratio = distFromCenter(dot.x, dot.y) / leafR;
          // Single internal rank must sit balanced near ~50%, never stretched
          // all the way out to 86%.
          expect(ratio, closeTo(0.50, 0.03));
        }
        final classR = distFromCenter(classDots.first.x, classDots.first.y);

        // Polar smoothstep Hermite curves must NEVER dip inward inside `classR`
        // even across 155-degree clades like Gammaproteobacteria.
        final curves = scene.segments
            .where((s) => s.kind == CladogramSegmentKind.cubicBezier)
            .toList();
        expect(curves, isNotEmpty);
        for (final seg in curves) {
          for (var s = 0; s <= 12; s++) {
            final t = s / 12.0;
            final mt = 1.0 - t;
            final x = mt * mt * mt * seg.x1 +
                3 * mt * mt * t * seg.cx1 +
                3 * mt * t * t * seg.cx2 +
                t * t * t * seg.x2;
            final y = mt * mt * mt * seg.y1 +
                3 * mt * mt * t * seg.cy1 +
                3 * mt * t * t * seg.cy2 +
                t * t * t * seg.y2;
            expect(
              distFromCenter(x, y),
              greaterThanOrEqualTo(classR - 0.5),
              reason: 'Polar curved branch dipped inward below the parent class ring',
            );
          }
        }

        // Major class labels must not be truncated with ellipsis and must share
        // uniform typography.
        final internalLabels =
            scene.labels.where((l) => !l.isLeaf && l.priority == 2).toList();
        expect(
          internalLabels.any((l) => l.text == 'Alphaproteobacteria'),
          isTrue,
          reason: 'Expected full Alphaproteobacteria in ${internalLabels.map((l) => l.text).toList()}',
        );
        expect(
          internalLabels.any((l) => l.text == 'Gammaproteobacteria'),
          isTrue,
          reason: 'Expected full Gammaproteobacteria in ${internalLabels.map((l) => l.text).toList()}',
        );
        expect(
          internalLabels.any((l) => l.text == 'Betaproteobacteria'),
          isTrue,
        );
        final firstSize = internalLabels.first.fontSize;
        for (final l in internalLabels) {
          expect(l.fontSize, closeTo(firstSize, 1e-4));
        }

        // Curved branch coalescing: every curved branch in SVG is emitted as a
        // single continuous <path> rather than piecewise C/L fragments, and XML
        // control characters in labels are stripped safely.
        final svg = CladogramSvgRenderer.renderToSvgString(scene);
        final branchMatch = RegExp(
          r'<g id="branches"[^>]*>([\s\S]*?)</g>',
        ).firstMatch(svg);
        expect(branchMatch, isNotNull);
        final branchGroup = branchMatch!.group(1)!;
        final svgPathCount = RegExp(r'<path\s').allMatches(branchGroup).length;
        // 78 total orders across 3 polytypic classes + 4 singleton classes
        // (<= 78 curved paths + 4 straight lines, far fewer than raw bezier count).
        expect(svgPathCount, lessThanOrEqualTo(scene.stats.tipCount));
        expect(svgPathCount, lessThan(curves.length ~/ 2));
      },
    );

    test(
      'prevents conventional A4 portrait label clipping, handles alignTips=false wedges/collisions, and strips XML control chars',
      () {
        final repo = TaxonomyRepository.openInMemory();
        addTearDown(repo.close);

        final nodes = <String>[
          '1\t|\t1\t|\tno rank\t|\t',
          '543\t|\t1\t|\tfamily\t|\t',
          '547\t|\t543\t|\tgenus\t|\t',
          '548\t|\t543\t|\torder\t|\t', // skipped rank under root if targeting species
        ];
        final names = <String>[
          '1\t|\troot\t|\t\t|\tscientific name\t|',
          '543\t|\tVeryLongFamilyNameRepeatedForHeaderOverflowCheckTaxonGroupComplex1234567890_ABCDEFGHIJKLMNOPQRST\t|\t\t|\tscientific name\t|',
          '547\t|\tEnterobacter\t|\t\t|\tscientific name\t|',
          '548\t|\tSkippedInnerOrderTaxon\t|\t\t|\tscientific name\t|',
        ];
        for (var i = 0; i < 12; i++) {
          final id = 3000 + i;
          nodes.add('$id\t|\t547\t|\tspecies\t|\t');
          final spName = i == 0
              ? 'Enterobacter exceedinglylongspeciesepithetcomplexclade_$i\u0007_ExtraDesignatorSuffixAlphaBetaGammaDelta'
              : 'Enterobacter species_name_variant_${i.toString().padLeft(2, '0')}';
          names.add('$id\t|\t$spName\t|\t\t|\tscientific name\t|');
          names.add('$id\t|\tcommon sample $i\t|\t\t|\tgenbank common name\t|');
        }

        TaxonomyRepository.populateFromLines(
          db: repo.db,
          nodesLines: nodes,
          namesLines: names,
        );

        final extraction = CladogramExtractor.extract(
          repository: repo,
          config: const CladogramExportConfig(
            rootTaxId: 543,
            targetRank: 'species',
            showCommonNames: true,
          ),
        );

        // 1. Conventional Fixed A4 Portrait: neither tip labels nor header overflow.
        final convPortrait = CladogramLayoutEngine.compute(
          extraction: extraction,
          config: const CladogramExportConfig(
            rootTaxId: 543,
            targetRank: 'species',
            layoutType: CladogramLayoutType.conventional,
            pagePreset: CladogramPagePreset.a4,
            orientation: CladogramPageOrientation.portrait,
            showCommonNames: true,
            showRankTags: true,
            showTaxIds: true,
          ),
        );
        for (final label in convPortrait.labels.where((l) => l.isLeaf)) {
          final estW = TaxonTypography.estimateSpansWidth(
            label.resolvedSpans,
            label.fontSize,
          );
          expect(
            label.x + estW,
            lessThanOrEqualTo(convPortrait.widthPt - convPortrait.marginPt + 2.0),
          );
        }
        final hf = convPortrait.fittedHeaderFooterFonts;
        expect(
          convPortrait.titleText.length * hf.titlePt * 0.60,
          lessThanOrEqualTo(convPortrait.widthPt - convPortrait.marginPt * 2 + 12.0),
        );

        // SVG output strips disallowed XML 1.0 control char \u0007.
        final svg = CladogramSvgRenderer.renderToSvgString(convPortrait);
        expect(svg.contains('\u0007'), isFalse);

        // 2. Circular with alignTips: false — sector wedges stop at clade leaf radius
        // and no internal label overlaps any leaf label.
        final circUnaligned = CladogramLayoutEngine.compute(
          extraction: extraction,
          config: const CladogramExportConfig(
            rootTaxId: 543,
            targetRank: 'species',
            layoutType: CladogramLayoutType.circular,
            alignTips: false,
            highlightPolytypicClades: true,
            internalLabelMode: InternalLabelMode.all,
          ),
        );
        expect(circUnaligned.sectorWedges, isNotEmpty);
        final allLabels = circUnaligned.labels
            .where((l) => l.priority > 0)
            .toList();
        for (var i = 0; i < allLabels.length; i++) {
          for (var j = i + 1; j < allLabels.length; j++) {
            final a = allLabels[i];
            final b = allLabels[j];
            if (a.isLeaf && b.isLeaf) continue;
            // Verify leaf vs internal never collide.
            final aw = TaxonTypography.estimateSpansWidth(a.resolvedSpans, a.fontSize);
            final bw = TaxonTypography.estimateSpansWidth(b.resolvedSpans, b.fontSize);
            final acos = math.cos(a.angleRad);
            final asin = math.sin(a.angleRad);
            final alocalCx = a.alignCenter ? 0.0 : (a.alignRight ? -aw * 0.5 : aw * 0.5);
            final acx = a.x + alocalCx * acos;
            final acy = a.y + alocalCx * asin;

            final bcos = math.cos(b.angleRad);
            final bsin = math.sin(b.angleRad);
            final blocalCx = b.alignCenter ? 0.0 : (b.alignRight ? -bw * 0.5 : bw * 0.5);
            final bcx = b.x + blocalCx * bcos;
            final bcy = b.y + blocalCx * bsin;

            final dx = bcx - acx;
            final dy = bcy - acy;
            bool sep(double ax, double ay) {
              final dist = (dx * ax + dy * ay).abs();
              final pa = (aw * 0.5) * (acos * ax + asin * ay).abs() +
                  (a.fontSize * 0.5) * (-asin * ax + acos * ay).abs();
              final pb = (bw * 0.5) * (bcos * ax + bsin * ay).abs() +
                  (b.fontSize * 0.5) * (-bsin * ax + bcos * ay).abs();
              return dist >= pa + pb;
            }
            final overlaps = !(sep(acos, asin) ||
                sep(-asin, acos) ||
                sep(bcos, bsin) ||
                sep(-bsin, bcos));
            expect(
              overlaps,
              isFalse,
              reason: 'Labels "${a.text}" and "${b.text}" should not overlap',
            );
          }
        }
      },
    );

    test(
      'places circular internal labels just over branches with thin safety halos and supports fontSizeScale',
      () {
        final repo = _buildSampleRepo();
        addTearDown(repo.close);

        final extraction = CladogramExtractor.extract(
          repository: repo,
          config: const CladogramExportConfig(
            rootTaxId: 40674,
            targetRank: 'species',
          ),
        );

        final sceneDefault = CladogramLayoutEngine.compute(
          extraction: extraction,
          config: const CladogramExportConfig(
            rootTaxId: 40674,
            targetRank: 'species',
            layoutType: CladogramLayoutType.circular,
            internalLabelMode: InternalLabelMode.all,
            fontSizeScale: 1.0,
          ),
        );

        final arcs = sceneDefault.segments
            .where((s) => s.kind == CladogramSegmentKind.arc)
            .toList();
        expect(arcs, isNotEmpty);
        final cx = arcs.first.centerX;
        final cy = arcs.first.centerY;

        final internalLabels = sceneDefault.labels
            .where((l) => !l.isLeaf && l.priority == 2)
            .toList();
        expect(internalLabels, isNotEmpty);
        for (final label in internalLabels) {
          final perpDist = ((label.x - cx) * (-math.sin(label.angleRad)) +
                  (label.y - cy) * math.cos(label.angleRad))
              .abs();
          expect(
            perpDist,
            greaterThanOrEqualTo(label.fontSize * 0.45),
            reason:
                'Circular internal label "${label.text}" should sit just over/under the spoke rather than centered on it',
          );
          expect(label.haloColorArgb, 0xFFFFFFFF);
          expect(label.haloWidthPt, inInclusiveRange(1.1, 1.85));
        }

        // Verify fontSizeScale adjusts both Auto-Fit and Fixed-Page typography
        for (final preset in [
          CladogramPagePreset.autoFit,
          CladogramPagePreset.a4,
        ]) {
          final small = CladogramLayoutEngine.compute(
            extraction: extraction,
            config: CladogramExportConfig(
              rootTaxId: 40674,
              targetRank: 'species',
              layoutType: CladogramLayoutType.circular,
              pagePreset: preset,
              internalLabelMode: InternalLabelMode.all,
              fontSizeScale: 0.75,
            ),
          );
          final medium = CladogramLayoutEngine.compute(
            extraction: extraction,
            config: CladogramExportConfig(
              rootTaxId: 40674,
              targetRank: 'species',
              layoutType: CladogramLayoutType.circular,
              pagePreset: preset,
              internalLabelMode: InternalLabelMode.all,
              fontSizeScale: 1.0,
            ),
          );
          final large = CladogramLayoutEngine.compute(
            extraction: extraction,
            config: CladogramExportConfig(
              rootTaxId: 40674,
              targetRank: 'species',
              layoutType: CladogramLayoutType.circular,
              pagePreset: preset,
              internalLabelMode: InternalLabelMode.all,
              fontSizeScale: 1.5,
            ),
          );
          expect(
            medium.stats.effectiveFontSizePt,
            greaterThan(small.stats.effectiveFontSizePt),
          );
          expect(
            large.stats.effectiveFontSizePt,
            greaterThan(medium.stats.effectiveFontSizePt),
          );
        }
      },
    );

    test(
      'supports 15,000-tip extraction cap and scales oversized PDF MediaBox within 14,000 pt',
      () async {
        final repo = TaxonomyRepository.openInMemory();
        addTearDown(repo.close);

        // Build an 11,000-tip tree (55 genera x 200 species) — above old 10,000 clamp.
        final nodes = <String>[
          '1\t|\t1\t|\tno rank\t|\t',
          '543\t|\t1\t|\tfamily\t|\t',
        ];
        final names = <String>[
          '1\t|\troot\t|\t\t|\tscientific name\t|',
          '543\t|\tBigFamily\t|\t\t|\tscientific name\t|',
        ];
        var nextId = 10000;
        for (var g = 0; g < 55; g++) {
          final gid = nextId++;
          final gName = 'Genus${g.toString().padLeft(2, '0')}';
          nodes.add('$gid\t|\t543\t|\tgenus\t|\t');
          names.add('$gid\t|\t$gName\t|\t\t|\tscientific name\t|');
          for (var s = 0; s < 200; s++) {
            final sid = nextId++;
            nodes.add('$sid\t|\t$gid\t|\tspecies\t|\t');
            names.add('$sid\t|\t$gName sp${s.toString().padLeft(3, '0')}\t|\t\t|\tscientific name\t|');
          }
        }
        TaxonomyRepository.populateFromLines(
          db: repo.db,
          nodesLines: nodes,
          namesLines: names,
        );

        final extraction = CladogramExtractor.extract(
          repository: repo,
          config: const CladogramExportConfig(
            rootTaxId: 543,
            targetRank: 'species',
            maxTips: 15000,
          ),
        );
        expect(extraction.tipCount, 11000);
        expect(extraction.truncatedByCap, isFalse);

        final scene = CladogramLayoutEngine.compute(
          extraction: extraction,
          config: const CladogramExportConfig(
            rootTaxId: 543,
            targetRank: 'species',
            maxTips: 15000,
            layoutType: CladogramLayoutType.conventional,
            pagePreset: CladogramPagePreset.autoFit,
          ),
        );
        expect(scene.heightPt, greaterThan(14000.0));

        // Verify CladogramPdfRenderer maps any scene > 14,000 pt onto a
        // compliant <= 14,000 pt MediaBox without crashing or losing content.
        final hugeMockScene = CladogramScene(
          widthPt: 4000.0,
          heightPt: 28000.0,
          backgroundColorArgb: 0xFFFFFFFF,
          dividerColorArgb: 0xFFCBD5E1,
          headerRuleY: 70.0,
          footerRuleY: 27950.0,
          marginPt: 36.0,
          segments: const [
            CladogramPathSegment.line(
              x1: 100.0,
              y1: 200.0,
              x2: 2000.0,
              y2: 27000.0,
              colorArgb: 0xFF0F766E,
              strokeWidth: 1.0,
            ),
          ],
          dots: const [],
          labels: const [
            CladogramLabel(
              text: 'Test species',
              x: 2010.0,
              y: 27000.0,
              fontSize: 10.5,
              colorArgb: 0xFF1E293B,
            ),
          ],
          titleText: 'BigFamily — Cladogram to Species',
          subtitleText: '11000 tips',
          footerLeftText: 'Generated by PhyloSurf',
          footerRightText: 'Vector Export',
          showHeaderAndFooter: true,
          stats: scene.stats,
        );

        final pdfBytes = await CladogramPdfRenderer.renderToBytes(
          hugeMockScene,
          allowSystemFonts: false,
          compress: false,
        );
        final pdfText = latin1.decode(pdfBytes, allowInvalid: true);
        final mediaBoxMatch = RegExp(
          r'/MediaBox\s*\[\s*0\s+0\s+([0-9.]+)\s+([0-9.]+)\s*\]',
        ).firstMatch(pdfText);
        expect(mediaBoxMatch, isNotNull);
        final mbW = double.parse(mediaBoxMatch!.group(1)!);
        final mbH = double.parse(mediaBoxMatch.group(2)!);
        expect(mbW, closeTo(2000.0, 0.5));
        expect(mbH, closeTo(14000.0, 0.5));
      },
    );
  });

  group('TaxonTypography', () {
    test('formats Latin epithets in italics and qualifiers/brackets in upright Roman', () {
      // Softened repeated genus + dark charcoal species epithet
      final eColi = TaxonTypography.formatTaxonSpans(
        scientificName: 'Escherichia coli',
        rank: 'species',
        italicizeEnabled: true,
        primaryColorArgb: TaxonTypography.kCharcoalArgb,
        repeatedGenusColorArgb: TaxonTypography.kRepeatedGenusSlateArgb,
        secondaryColorArgb: 0xFF64748B,
        polytypicParentGenus: 'Escherichia',
        softenRepeatedGenus: true,
        abbreviateRepeatedGenus: false,
      );
      expect(eColi.length, 2);
      expect(eColi[0].text, 'Escherichia');
      expect(eColi[0].italic, isTrue);
      expect(eColi[0].colorArgb, TaxonTypography.kRepeatedGenusSlateArgb);
      expect(eColi[1].text, ' coli');
      expect(eColi[1].italic, isTrue);
      expect(eColi[1].colorArgb, TaxonTypography.kCharcoalArgb);

      // Abbreviated polytypic genus
      final eCloacaeAbbr = TaxonTypography.formatTaxonSpans(
        scientificName: 'Enterobacter cloacae complex clade K',
        rank: 'species',
        italicizeEnabled: true,
        primaryColorArgb: TaxonTypography.kCharcoalArgb,
        repeatedGenusColorArgb: TaxonTypography.kRepeatedGenusSlateArgb,
        secondaryColorArgb: 0xFF64748B,
        polytypicParentGenus: 'Enterobacter',
        softenRepeatedGenus: true,
        abbreviateRepeatedGenus: true,
      );
      expect(TaxonTypography.plainTextOf(eCloacaeAbbr), 'E. cloacae complex clade K');
      expect(eCloacaeAbbr[0].text, 'E.');
      expect(eCloacaeAbbr[0].italic, isTrue);
      expect(eCloacaeAbbr[1].text, ' cloacae');
      expect(eCloacaeAbbr[1].italic, isTrue);
      expect(eCloacaeAbbr[2].text, ' complex clade K');
      expect(eCloacaeAbbr[2].italic, isFalse);

      // Singleton species matches polytypic species styling (soft-slate italic
      // genus + dark-charcoal italic epithet, never bold, never abbreviated).
      final singleton = TaxonTypography.formatTaxonSpans(
        scientificName: 'Yokenella regensburgei',
        rank: 'species',
        italicizeEnabled: true,
        primaryColorArgb: TaxonTypography.kCharcoalArgb,
        repeatedGenusColorArgb: TaxonTypography.kRepeatedGenusSlateArgb,
        secondaryColorArgb: 0xFF64748B,
        polytypicParentGenus: null,
        softenRepeatedGenus: true,
        abbreviateRepeatedGenus: true,
      );
      expect(singleton.length, 2);
      expect(singleton[0].text, 'Yokenella');
      expect(singleton[0].italic, isTrue);
      expect(singleton[0].bold, isFalse);
      expect(singleton[0].colorArgb, TaxonTypography.kRepeatedGenusSlateArgb);
      expect(singleton[1].text, ' regensburgei');
      expect(singleton[1].italic, isTrue);
      expect(singleton[1].bold, isFalse);
      expect(singleton[1].colorArgb, TaxonTypography.kCharcoalArgb);

      // Bracketed provisional genus stays upright Roman while epithet is italic
      final bracketed = TaxonTypography.formatTaxonSpans(
        scientificName: '[Enterobacter] lignolyticus',
        rank: 'species',
        italicizeEnabled: true,
        primaryColorArgb: TaxonTypography.kCharcoalArgb,
        repeatedGenusColorArgb: TaxonTypography.kRepeatedGenusSlateArgb,
        secondaryColorArgb: 0xFF64748B,
      );
      expect(bracketed[0].text, '[Enterobacter]');
      expect(bracketed[0].italic, isFalse);
      expect(bracketed[1].text, ' lignolyticus');
      expect(bracketed[1].italic, isTrue);

      // Open-nomenclature qualifiers (`cf.`, `genomosp.`, strain code) stay Roman
      final cfStrain = TaxonTypography.formatTaxonSpans(
        scientificName: 'Enterobacter cf. cloacae SF-2015a',
        rank: 'species',
        italicizeEnabled: true,
        primaryColorArgb: TaxonTypography.kCharcoalArgb,
        repeatedGenusColorArgb: TaxonTypography.kRepeatedGenusSlateArgb,
        secondaryColorArgb: 0xFF64748B,
      );
      expect(cfStrain.firstWhere((s) => s.text.contains('cf.')).italic, isFalse);
      expect(cfStrain.firstWhere((s) => s.text.contains('cloacae')).italic, isTrue);
      expect(cfStrain.firstWhere((s) => s.text.contains('SF-2015a')).italic, isFalse);

      // ICZN zoological subspecies trinomial: all 3 Latin words italicized
      final neanderthal = TaxonTypography.formatTaxonSpans(
        scientificName: 'Homo sapiens neanderthalensis',
        rank: 'subspecies',
        italicizeEnabled: true,
        primaryColorArgb: TaxonTypography.kCharcoalArgb,
        repeatedGenusColorArgb: TaxonTypography.kRepeatedGenusSlateArgb,
        secondaryColorArgb: 0xFF64748B,
      );
      expect(neanderthal[0].text, 'Homo');
      expect(neanderthal[0].italic, isTrue);
      expect(neanderthal[0].colorArgb, TaxonTypography.kRepeatedGenusSlateArgb);
      expect(neanderthal[1].text, ' sapiens neanderthalensis');
      expect(neanderthal[1].italic, isTrue);
      expect(neanderthal[1].colorArgb, TaxonTypography.kCharcoalArgb);

      // Subspecies + capitalized serovar (`Typhimurium`) stays upright Roman
      final salmonella = TaxonTypography.formatTaxonSpans(
        scientificName: 'Salmonella enterica subsp. enterica serovar Typhimurium',
        rank: 'subspecies',
        italicizeEnabled: true,
        primaryColorArgb: TaxonTypography.kCharcoalArgb,
        repeatedGenusColorArgb: TaxonTypography.kRepeatedGenusSlateArgb,
        secondaryColorArgb: 0xFF64748B,
      );
      expect(salmonella.firstWhere((s) => s.text.contains('Salmonella')).italic, isTrue);
      expect(salmonella.firstWhere((s) => s.text.contains('subsp.')).italic, isFalse);
      expect(salmonella.firstWhere((s) => s.text.contains('serovar')).italic, isFalse);
      expect(salmonella.firstWhere((s) => s.text.contains('Typhimurium')).italic, isFalse);

      // Botanical hybrid (`×`) stays upright Roman while epithets stay italic
      final hybrid = TaxonTypography.formatTaxonSpans(
        scientificName: 'Citrus × sinensis',
        rank: 'species',
        italicizeEnabled: true,
        primaryColorArgb: TaxonTypography.kCharcoalArgb,
        repeatedGenusColorArgb: TaxonTypography.kRepeatedGenusSlateArgb,
        secondaryColorArgb: 0xFF64748B,
      );
      expect(hybrid[0].text, 'Citrus');
      expect(hybrid[0].italic, isTrue);
      expect(hybrid[1].text, ' ×');
      expect(hybrid[1].italic, isFalse);
      expect(hybrid[2].text, ' sinensis');
      expect(hybrid[2].italic, isTrue);

      // Candidatus keeps Candidatus upright Roman and softens/italicizes genus + epithet
      final candidatus = TaxonTypography.formatTaxonSpans(
        scientificName: 'Candidatus Carsonella ruddii',
        rank: 'species',
        italicizeEnabled: true,
        primaryColorArgb: TaxonTypography.kCharcoalArgb,
        repeatedGenusColorArgb: TaxonTypography.kRepeatedGenusSlateArgb,
        secondaryColorArgb: 0xFF64748B,
      );
      expect(candidatus[0].text, 'Candidatus');
      expect(candidatus[0].italic, isFalse);
      expect(candidatus[1].text, ' Carsonella');
      expect(candidatus[1].italic, isTrue);
      expect(candidatus[1].colorArgb, TaxonTypography.kRepeatedGenusSlateArgb);
      expect(candidatus[2].text, ' ruddii');
      expect(candidatus[2].italic, isTrue);
      expect(candidatus[2].colorArgb, TaxonTypography.kCharcoalArgb);

      // Internal clade formatting keeps qualifiers and [brackets] upright bold
      final complexInternal = TaxonTypography.formatInternalCladeSpans(
        scientificName: 'Enterobacter cloacae complex',
        rank: 'species group',
        italicizeEnabled: true,
        primaryColorArgb: 0xFF0F766E,
        secondaryColorArgb: 0xFF64748B,
      );
      expect(complexInternal[0].text, 'Enterobacter cloacae');
      expect(complexInternal[0].italic, isTrue);
      expect(complexInternal[0].bold, isTrue);
      expect(complexInternal[1].text, ' complex');
      expect(complexInternal[1].italic, isFalse);
      expect(complexInternal[1].bold, isTrue);

      final bracketInternal = TaxonTypography.formatInternalCladeSpans(
        scientificName: '[Candida]',
        rank: 'genus',
        italicizeEnabled: true,
        primaryColorArgb: 0xFF0F766E,
        secondaryColorArgb: 0xFF64748B,
      );
      expect(bracketInternal.single.text, '[Candida]');
      expect(bracketInternal.single.italic, isFalse);
      expect(bracketInternal.single.bold, isTrue);
    });
  });

  group('CladogramExportWorker (background isolate)', () {
    test('runs preview and PDF export in a background isolate without blocking', () async {
      final tempDir = await Directory.systemTemp.createTemp('phylosurf_pdf_');
      addTearDown(() async {
        if (tempDir.existsSync()) {
          await tempDir.delete(recursive: true);
        }
      });

      final dbPath = p.join(tempDir.path, 'taxonomy.db');
      final repo = _buildSampleRepo(filePath: dbPath);
      repo.close();

      final worker = CladogramExportWorker(dbPath: dbPath);
      addTearDown(worker.close);

      const baseConfig = CladogramExportConfig(
        rootTaxId: 40674,
        targetRank: 'family',
        layoutType: CladogramLayoutType.circular,
      );

      final scene = await worker.computePreview(baseConfig);
      expect(scene, isNotNull);
      expect(scene!.stats.tipCount, 4);

      final outPath = p.join(tempDir.path, 'mammalia_circular.pdf');
      final exported = await worker.exportToPdf(
        config: baseConfig,
        outputPath: outPath,
      );

      expect(exported.outputPath, outPath);
      expect(exported.byteCount, greaterThan(500));
      final outFile = File(outPath);
      expect(outFile.existsSync(), isTrue);
      final bytes = await outFile.readAsBytes();
      expect(ascii.decode(bytes.sublist(0, 7)), '%PDF-1.');

      // Atomic export leaves no stray .tmp.* files in output directory.
      final strayTemps = tempDir
          .listSync()
          .where((e) => p.basename(e.path).contains('.tmp.'))
          .toList();
      expect(strayTemps, isEmpty);
    });

    test('serializes close() during startup and releases SQLite file lock cleanly', () async {
      final tempDir = await Directory.systemTemp.createTemp('phylosurf_lock_');
      addTearDown(() async {
        if (tempDir.existsSync()) {
          await tempDir.delete(recursive: true);
        }
      });

      final dbPath = p.join(tempDir.path, 'taxonomy.db');
      final repo = _buildSampleRepo(filePath: dbPath);
      repo.close();

      final worker = CladogramExportWorker(dbPath: dbPath);
      unawaited(worker.start());
      await worker.close();

      // Must be immediately deletable on Windows without PathAccessException.
      File(dbPath).deleteSync();
      expect(File(dbPath).existsSync(), isFalse);
    });
  });

  group('Bundled static Roboto fonts & sandbox-safe writes', () {
    CladogramFontBundle loadBundledRoboto() {
      Uint8List readFont(String name) =>
          File(p.join('assets', 'fonts', name)).readAsBytesSync();
      return CladogramFontBundle(
        regular: readFont('Roboto-Regular.ttf'),
        italic: readFont('Roboto-Italic.ttf'),
        bold: readFont('Roboto-Bold.ttf'),
        boldItalic: readFont('Roboto-BoldItalic.ttf'),
      );
    }

    CladogramScene buildUnicodeScene() {
      return const CladogramScene(
        widthPt: 400,
        heightPt: 260,
        backgroundColorArgb: 0xFFFFFFFF,
        dividerColorArgb: 0xFFE2E8F0,
        headerRuleY: 48,
        footerRuleY: 220,
        marginPt: 20,
        segments: <CladogramPathSegment>[],
        dots: <CladogramNodeDot>[],
        labels: <CladogramLabel>[
          CladogramLabel(
            text: 'Citrus × sinensis — clade · 1',
            x: 40,
            y: 120,
            fontSize: 10,
            colorArgb: 0xFF0F172A,
            spans: <CladogramTextSpan>[
              CladogramTextSpan(
                text: 'Citrus',
                colorArgb: 0xFF0F172A,
                italic: true,
              ),
              CladogramTextSpan(
                text: ' × ',
                colorArgb: 0xFF64748B,
              ),
              CladogramTextSpan(
                text: 'sinensis',
                colorArgb: 0xFF0F172A,
                italic: true,
              ),
              CladogramTextSpan(
                text: ' — clade · 1',
                colorArgb: 0xFF0F172A,
                bold: true,
                italic: true,
              ),
            ],
          ),
        ],
        titleText: 'Citrus — Cladogram · 1',
        subtitleText: 'Hybrid × Comparison · Vector',
        footerLeftText: 'PhyloSurf — Taxonomy · 1',
        footerRightText: '1 × 1',
        showHeaderAndFooter: true,
        stats: CladogramSceneStats(
          rootName: 'Citrus',
          rootRank: 'genus',
          targetRank: 'species',
          tipCount: 1,
          totalNodes: 2,
          maxDepth: 1,
          truncatedByCap: false,
          skippedRankLeafCount: 0,
          widthPt: 400,
          heightPt: 260,
          effectiveFontSizePt: 10,
          isCrowded: false,
          clampedToMaxPageSize: false,
        ),
      );
    }

    test('detects OpenType fvar table and bundled Roboto TTFs are static', () {
      // Synthetic sfnt header with 2 tables: 'cmap' and 'fvar'
      final withFvar = Uint8List(12 + 2 * 16);
      withFvar[4] = 0;
      withFvar[5] = 2;
      withFvar.setRange(12, 16, ascii.encode('cmap'));
      withFvar.setRange(28, 32, ascii.encode('fvar'));
      expect(CladogramPdfRenderer.hasOpenTypeFvarTable(withFvar), isTrue);

      // Synthetic sfnt header without 'fvar'
      final withoutFvar = Uint8List(12 + 2 * 16);
      withoutFvar[4] = 0;
      withoutFvar[5] = 2;
      withoutFvar.setRange(12, 16, ascii.encode('cmap'));
      withoutFvar.setRange(28, 32, ascii.encode('head'));
      expect(CladogramPdfRenderer.hasOpenTypeFvarTable(withoutFvar), isFalse);

      // Truncated / out-of-bounds headers return false safely
      expect(CladogramPdfRenderer.hasOpenTypeFvarTable(Uint8List(8)), isFalse);
      final badBounds = Uint8List(12 + 2 * 16);
      badBounds[4] = 0;
      badBounds[5] = 5;
      expect(CladogramPdfRenderer.hasOpenTypeFvarTable(badBounds), isFalse);

      for (final fileName in const [
        'Roboto-Regular.ttf',
        'Roboto-Italic.ttf',
        'Roboto-Bold.ttf',
        'Roboto-BoldItalic.ttf',
      ]) {
        final file = File(p.join('assets', 'fonts', fileName));
        expect(file.existsSync(), isTrue, reason: 'Missing $fileName');
        final bytes = file.readAsBytesSync();
        expect(
          CladogramPdfRenderer.hasOpenTypeFvarTable(bytes),
          isFalse,
          reason: '$fileName must be a static TTF without an fvar table',
        );
      }
    });

    test(
      'embeds bundled static Roboto fonts with Unicode and rejects fvar or duplicate styles',
      () async {
        final bundle = loadBundledRoboto();
        final scene = buildUnicodeScene();

        final embeddedPdf = await CladogramPdfRenderer.renderToBytes(
          scene,
          allowSystemFonts: false,
          compress: false,
          bundledFonts: bundle,
        );
        final embeddedText = latin1.decode(embeddedPdf, allowInvalid: true);
        expect(embeddedText, contains('/FontFile2'));
        expect(embeddedText, isNot(contains('/BaseFont/Helvetica')));

        // Reject when italic has a synthetic 'fvar' table -> falls back safely
        final fvarItalic = Uint8List.fromList(bundle.italic);
        fvarItalic.setRange(12, 16, ascii.encode('fvar'));
        final fvarPdf = await CladogramPdfRenderer.renderToBytes(
          scene,
          allowSystemFonts: false,
          compress: false,
          bundledFonts: CladogramFontBundle(
            regular: bundle.regular,
            italic: fvarItalic,
            bold: bundle.bold,
            boldItalic: bundle.boldItalic,
          ),
        );
        final fvarText = latin1.decode(fvarPdf, allowInvalid: true);
        expect(fvarText, isNot(contains('/FontFile2')));
        expect(fvarText, contains('/BaseFont/Helvetica'));
        expect(fvarText, contains('Citrus - Cladogram | 1'));
        expect(fvarText, contains('Hybrid x Comparison | Vector'));

        // Reject when italic bytes are identical to regular -> falls back safely
        final duplicatePdf = await CladogramPdfRenderer.renderToBytes(
          scene,
          allowSystemFonts: false,
          compress: false,
          bundledFonts: CladogramFontBundle(
            regular: bundle.regular,
            italic: bundle.regular,
            bold: bundle.bold,
            boldItalic: bundle.boldItalic,
          ),
        );
        final duplicateText = latin1.decode(duplicatePdf, allowInvalid: true);
        expect(duplicateText, isNot(contains('/FontFile2')));
        expect(duplicateText, contains('/BaseFont/Helvetica'));
      },
    );

    test(
      'writeCladogramBytesAtomically overwrites cleanly and falls back on sandbox EPERM',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('phylosurf_write_');
        addTearDown(() async {
          if (tempDir.existsSync()) {
            await tempDir.delete(recursive: true);
          }
        });

        final outPath = p.join(tempDir.path, 'cladogram.pdf');
        final firstBytes = Uint8List.fromList(ascii.encode('%PDF-1.5\nfirst\n'));
        final secondBytes = Uint8List.fromList(ascii.encode('%PDF-1.5\nsecond\n'));

        await writeCladogramBytesAtomically(outPath, firstBytes);
        expect(File(outPath).readAsBytesSync(), firstBytes);

        // Overwrite atomically and verify no stray .tmp.* files remain
        await writeCladogramBytesAtomically(outPath, secondBytes);
        expect(File(outPath).readAsBytesSync(), secondBytes);
        expect(
          tempDir.listSync().where((e) => p.basename(e.path).contains('.tmp.')),
          isEmpty,
        );

        // Simulate macOS App Sandbox Powerbox EPERM on sibling temp file write
        final fallbackBytes = Uint8List.fromList(ascii.encode('%PDF-1.5\nsandbox\n'));
        await writeCladogramBytesAtomically(
          outPath,
          fallbackBytes,
          beforeTempWriteForTest: (tempFile) async {
            throw FileSystemException(
              'Operation not permitted',
              tempFile.path,
              const OSError('EPERM', 1),
            );
          },
        );
        expect(File(outPath).readAsBytesSync(), fallbackBytes);
        expect(
          tempDir.listSync().where((e) => p.basename(e.path).contains('.tmp.')),
          isEmpty,
        );
      },
    );

    test(
      'CladogramExportWorker transfers bundledFonts across isolates cleanly',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('phylosurf_worker_fonts_');
        addTearDown(() async {
          if (tempDir.existsSync()) {
            await tempDir.delete(recursive: true);
          }
        });

        final dbPath = p.join(tempDir.path, 'taxonomy.db');
        final repo = _buildSampleRepo(filePath: dbPath);
        repo.close();

        final worker = CladogramExportWorker(
          dbPath: dbPath,
          bundledFonts: loadBundledRoboto(),
        );
        addTearDown(worker.close);

        final outPath = p.join(tempDir.path, 'with_bundled_fonts.pdf');
        final result = await worker.exportToPdf(
          config: const CladogramExportConfig(
            rootTaxId: 40674,
            targetRank: 'species',
            layoutType: CladogramLayoutType.conventional,
          ),
          outputPath: outPath,
        );
        expect(result.byteCount, greaterThan(500));
        expect(File(outPath).existsSync(), isTrue);
        final header = ascii.decode(
          File(outPath).readAsBytesSync().sublist(0, 7),
        );
        expect(header, '%PDF-1.');
      },
    );
  });
}
