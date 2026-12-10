import 'package:flutter_test/flutter_test.dart';
import 'package:ncbi_taxonomy_explorer/scanner/latin_name_extractor.dart';
import 'package:ncbi_taxonomy_explorer/scanner/ocr_models.dart';

OcrFrame _frameFromLines(List<List<String>> blockLines, {int timestampMs = 0}) {
  final blocks = <OcrTextBlock>[];
  for (var b = 0; b < blockLines.length; b++) {
    final lines = <OcrTextLine>[];
    for (var l = 0; l < blockLines[b].length; l++) {
      final lineText = blockLines[b][l];
      final top = 0.05 * l;
      final bottom = top + 0.04;
      final words = lineText.trim().isEmpty
          ? const <String>[]
          : lineText.trim().split(RegExp(r'\s+'));
      final tokens = <OcrToken>[];
      for (var w = 0; w < words.length; w++) {
        final left = 0.05 + 0.1 * w;
        tokens.add(
          OcrToken(
            text: words[w],
            box: NormalizedRect(
              left: left,
              top: top,
              right: (left + 0.08).clamp(0.0, 1.0),
              bottom: bottom.clamp(0.0, 1.0),
            ),
          ),
        );
      }
      lines.add(
        OcrTextLine(
          text: lineText,
          box: NormalizedRect(
            left: 0.05,
            top: top,
            right: 0.9,
            bottom: bottom.clamp(0.0, 1.0),
          ),
          tokens: tokens,
        ),
      );
    }
    blocks.add(
      OcrTextBlock(
        text: blockLines[b].join('\n'),
        box: NormalizedRect(left: 0.05, top: 0.0, right: 0.9, bottom: 0.9),
        lines: lines,
      ),
    );
  }
  return OcrFrame(timestampMs: timestampMs, blocks: blocks);
}

void main() {
  group('LatinNameExtractor - binomials and trinomials', () {
    test('extracts standard binomials and bracketed provisional genera', () {
      final frame = _frameFromLines([
        ['The African lion (Panthera leo).', '[Candida] auris is emerging.'],
      ]);

      final candidates = LatinNameExtractor.extract(
        frame,
        binomialsOnly: true,
      );

      final lookupTexts = candidates.map((c) => c.lookupText).toSet();
      expect(lookupTexts, contains('Panthera leo'));
      expect(lookupTexts, contains('[Candida] auris'));
      expect(lookupTexts, isNot(contains('The African')));

      final leo = candidates.firstWhere((c) => c.lookupText == 'Panthera leo');
      expect(leo.kind, ScanCandidateKind.binomial);
      expect(leo.rawText, '(Panthera leo).');
    });

    test('extracts 4-token trinomials and normalizes ssp./forma markers', () {
      final frame = _frameFromLines([
        [
          'Brassica oleracea var. italica,',
          'Homo sapiens ssp. neanderthalensis;',
          'Salmo trutta forma fario!',
          'Escherichia coli f. alcalescens.',
        ],
      ]);

      final candidates = LatinNameExtractor.extract(
        frame,
        binomialsOnly: true,
      );

      final trinomials = candidates
          .where((c) => c.kind == ScanCandidateKind.trinomial)
          .map((c) => c.lookupText)
          .toSet();

      expect(
        trinomials,
        containsAll(<String>[
          'Brassica oleracea var. italica',
          'Homo sapiens subsp. neanderthalensis',
          'Salmo trutta f. fario',
          'Escherichia coli f. alcalescens',
        ]),
      );
    });

    test('extracts 3-token trinomials and hybrids (× and x)', () {
      final frame = _frameFromLines([
        [
          'Canis lupus familiaris',
          'Citrus × sinensis',
          'Fragaria x ananassa',
        ],
      ]);

      final candidates = LatinNameExtractor.extract(
        frame,
        binomialsOnly: true,
      );

      expect(
        candidates.any(
          (c) =>
              c.kind == ScanCandidateKind.trinomial &&
              c.lookupText == 'Canis lupus familiaris',
        ),
        isTrue,
      );
      expect(
        candidates.any(
          (c) =>
              c.kind == ScanCandidateKind.binomial &&
              c.lookupText == 'Citrus x sinensis' &&
              c.rawText == 'Citrus × sinensis',
        ),
        isTrue,
      );
      expect(
        candidates.any(
          (c) =>
              c.kind == ScanCandidateKind.binomial &&
              c.lookupText == 'Fragaria x ananassa',
        ),
        isTrue,
      );
    });
  });

  group('LatinNameExtractor - token cleaning and rejections', () {
    test('normalizes ligatures and removes soft hyphens', () {
      final frame = _frameFromLines([
        ['Trifolium ﬁliforme', 'Rhododendron ﬂavum', 'Pan\u00ADthera tigris'],
      ]);

      final candidates = LatinNameExtractor.extract(
        frame,
        binomialsOnly: true,
      );

      final lookups = candidates.map((c) => c.lookupText).toSet();
      expect(lookups, contains('Trifolium filiforme'));
      expect(lookups, contains('Rhododendron flavum'));
      expect(lookups, contains('Panthera tigris'));
    });

    test('preserves period on initials and markers while stripping on words', () {
      final frame = _frameFromLines([
        ['"E. coli," and "Panthera leo."'],
      ]);

      final candidates = LatinNameExtractor.extract(
        frame,
        binomialsOnly: true,
      );

      final lookups = candidates.map((c) => c.lookupText).toSet();
      expect(lookups, contains('E. coli'));
      expect(lookups, contains('Panthera leo'));
    });

    test('rejects digits, @, /, URLs, ALL-CAPS acronyms, and stoplist words',
        () {
      final frame = _frameFromLines([
        [
          'DNA RNA PCR NCBI USA',
          'https://ncbi.nlm.nih.gov www.example.com user@example.org',
          'Strain1 covid-19 a/b 1998',
          'Panthera spp. and Panthera common and Table species',
        ],
      ]);

      final candidates = LatinNameExtractor.extract(
        frame,
        binomialsOnly: false,
      );

      final lookups = candidates.map((c) => c.lookupText).toSet();
      expect(lookups, isNot(contains('DNA')));
      expect(lookups, isNot(contains('NCBI')));
      expect(lookups, isNot(contains('Panthera spp')));
      expect(lookups, isNot(contains('Panthera common')));
      expect(lookups, isNot(contains('Table species')));
      expect(lookups, contains('Panthera'));
    });

    test('does not join tokens across comma or sentence period', () {
      final frame = _frameFromLines([
        ['Panthera, tigris. Acinonyx; jubatus'],
      ]);

      final candidates = LatinNameExtractor.extract(
        frame,
        binomialsOnly: true,
      );

      final lookups = candidates.map((c) => c.lookupText).toSet();
      expect(lookups, isNot(contains('Panthera tigris')));
      expect(lookups, isNot(contains('Acinonyx jubatus')));
    });
  });

  group('LatinNameExtractor - line wraps and hyphenation', () {
    test('joins cross-line Genus + species with union bounding box', () {
      final boxGenus =
          NormalizedRect(left: 0.7, top: 0.1, right: 0.9, bottom: 0.2);
      final boxSpecies =
          NormalizedRect(left: 0.1, top: 0.22, right: 0.25, bottom: 0.32);

      final frame = OcrFrame(
        timestampMs: 100,
        blocks: [
          OcrTextBlock(
            text: 'The lion Panthera\nleo lives here',
            box: NormalizedRect(left: 0.1, top: 0.1, right: 0.9, bottom: 0.35),
            lines: [
              OcrTextLine(
                text: 'The lion Panthera',
                box: NormalizedRect(left: 0.1, top: 0.1, right: 0.9, bottom: 0.2),
                tokens: [
                  OcrToken(
                    text: 'The',
                    box: NormalizedRect(left: 0.1, top: 0.1, right: 0.2, bottom: 0.2),
                  ),
                  OcrToken(
                    text: 'lion',
                    box: NormalizedRect(left: 0.3, top: 0.1, right: 0.5, bottom: 0.2),
                  ),
                  OcrToken(text: 'Panthera', box: boxGenus),
                ],
              ),
              OcrTextLine(
                text: 'leo lives here',
                box: NormalizedRect(left: 0.1, top: 0.22, right: 0.6, bottom: 0.32),
                tokens: [
                  OcrToken(text: 'leo', box: boxSpecies),
                  OcrToken(
                    text: 'lives',
                    box: NormalizedRect(left: 0.3, top: 0.22, right: 0.45, bottom: 0.32),
                  ),
                  OcrToken(
                    text: 'here',
                    box: NormalizedRect(left: 0.48, top: 0.22, right: 0.6, bottom: 0.32),
                  ),
                ],
              ),
            ],
          ),
        ],
      );

      final candidates = LatinNameExtractor.extract(
        frame,
        binomialsOnly: false,
      );

      final leo = candidates.firstWhere((c) => c.lookupText == 'Panthera leo');
      expect(leo.kind, ScanCandidateKind.binomial);
      expect(leo.box, boxGenus.union(boxSpecies));
    });

    test('handles simple end-of-line hyphenation across lines', () {
      final frame = _frameFromLines([
        ['Pan-', 'thera leo'],
        ['Panthera melano-', 'cephala'],
        ['Felid-', 'ae'],
      ]);

      final candidates = LatinNameExtractor.extract(
        frame,
        binomialsOnly: false,
      );

      final lookups = candidates.map((c) => c.lookupText).toSet();
      expect(lookups, contains('Panthera leo'));
      expect(lookups, contains('Panthera melanocephala'));
      expect(lookups, contains('Felidae'));
    });
  });

  group('LatinNameExtractor - abbreviated binomials', () {
    test('emits abbreviatedBinomial fallback when no matching genus exists', () {
      final frame = _frameFromLines([
        ['E. coli and C. elegans'],
      ]);

      final candidates = LatinNameExtractor.extract(
        frame,
        binomialsOnly: true,
      );

      final eColi = candidates.firstWhere((c) => c.lookupText == 'E. coli');
      expect(eColi.kind, ScanCandidateKind.abbreviatedBinomial);
      expect(eColi.abbreviatedInitial, 'E');
      expect(eColi.abbreviatedEpithet, 'coli');

      final cElegans =
          candidates.firstWhere((c) => c.lookupText == 'C. elegans');
      expect(cElegans.kind, ScanCandidateKind.abbreviatedBinomial);
      expect(cElegans.abbreviatedInitial, 'C');
      expect(cElegans.abbreviatedEpithet, 'elegans');
    });

    test('expands abbreviated binomial using frameGenera and knownGenera (cap 3) plus fallback',
        () {
      final frame = _frameFromLines([
        ['Escherichia is studied alongside E. coli.'],
      ]);

      final candidates = LatinNameExtractor.extract(
        frame,
        binomialsOnly: true,
        knownGenera: {'Enterobacter', 'Erwinia', 'Edwardsiella'},
      );

      final expanded = candidates
          .where((c) => c.kind == ScanCandidateKind.binomial)
          .map((c) => c.lookupText)
          .toList();

      // Frame genus (`Escherichia`) is prioritized first, capped at 3 total.
      expect(expanded.length, 3);
      expect(expanded.first, 'Escherichia coli');
      expect(expanded, containsAll(['Escherichia coli', 'Enterobacter coli', 'Erwinia coli']));

      // Fallback abbreviatedBinomial is still emitted.
      expect(
        candidates.any(
          (c) =>
              c.kind == ScanCandidateKind.abbreviatedBinomial &&
              c.lookupText == 'E. coli',
        ),
        isTrue,
      );
    });
  });

  group('LatinNameExtractor - uninomials, stoplist, overlap, and cap', () {
    test('filters English/signage uninomials while keeping valid taxa and suffixes',
        () {
      final frame = _frameFromLines([
        [
          'Cancer Data May Iris Axis Beta Whales Bacterium Museum Monday',
          'Felidae Panthera Rosaceae Pseudomonas Homo Mus Zea',
          'Cancer pagurus and Iris germanica and Beta vulgaris',
        ],
      ]);

      final candidates = LatinNameExtractor.extract(
        frame,
        binomialsOnly: false,
      );

      final uninomials = candidates
          .where((c) => c.kind == ScanCandidateKind.uninomial)
          .map((c) => c.lookupText)
          .toSet();
      final binomials = candidates
          .where((c) => c.kind == ScanCandidateKind.binomial)
          .map((c) => c.lookupText)
          .toSet();

      expect(
        uninomials,
        isNot(
          anyOf(<String>[
            'Cancer',
            'Data',
            'May',
            'Iris',
            'Axis',
            'Beta',
            'Whales',
            'Bacterium',
            'Museum',
            'Monday',
          ]),
        ),
      );

      expect(
        uninomials,
        containsAll(<String>[
          'Felidae',
          'Panthera',
          'Rosaceae',
          'Pseudomonas',
          'Homo',
          'Mus',
          'Zea',
        ]),
      );

      final felidae = candidates.firstWhere(
        (c) =>
            c.kind == ScanCandidateKind.uninomial && c.lookupText == 'Felidae',
      );
      expect(felidae.hasStrongTaxonomicSuffix, isTrue);

      final panthera = candidates.firstWhere(
        (c) =>
            c.kind == ScanCandidateKind.uninomial && c.lookupText == 'Panthera',
      );
      expect(panthera.hasStrongTaxonomicSuffix, isFalse);

      expect(
        binomials,
        containsAll(<String>[
          'Cancer pagurus',
          'Iris germanica',
          'Beta vulgaris',
        ]),
      );
    });

    test('retains uninomial overlapping a 2-token candidate (Felidae family)', () {
      final frame = _frameFromLines([
        ['Felidae family'],
      ]);

      final candidates = LatinNameExtractor.extract(
        frame,
        binomialsOnly: false,
      );

      expect(
        candidates.any(
          (c) =>
              c.kind == ScanCandidateKind.uninomial &&
              c.lookupText == 'Felidae',
        ),
        isTrue,
      );
    });

    test('skips all uninomials when binomialsOnly is true', () {
      final frame = _frameFromLines([
        ['Felidae Panthera Panthera leo E. coli'],
      ]);

      final candidates = LatinNameExtractor.extract(
        frame,
        binomialsOnly: true,
      );

      expect(
        candidates.any((c) => c.kind == ScanCandidateKind.uninomial),
        isFalse,
      );
      expect(
        candidates.any(
          (c) =>
              c.kind == ScanCandidateKind.binomial &&
              c.lookupText == 'Panthera leo',
        ),
        isTrue,
      );
      expect(
        candidates.any(
          (c) =>
              c.kind == ScanCandidateKind.abbreviatedBinomial &&
              c.lookupText == 'E. coli',
        ),
        isTrue,
      );
    });

    test('deduplicates identical (candidateKey, kind) keeping largest box', () {
      final smallBox = NormalizedRect(
        left: 0.1,
        top: 0.1,
        right: 0.2,
        bottom: 0.15,
      );
      final largeBox = NormalizedRect(
        left: 0.1,
        top: 0.4,
        right: 0.5,
        bottom: 0.55,
      );

      final frame = OcrFrame(
        timestampMs: 0,
        blocks: [
          OcrTextBlock(
            text: 'Panthera leo\nPanthera leo',
            box: NormalizedRect(left: 0, top: 0, right: 1, bottom: 1),
            lines: [
              OcrTextLine(
                text: 'Panthera leo',
                box: smallBox,
                tokens: [
                  OcrToken(
                    text: 'Panthera',
                    box: NormalizedRect(
                      left: smallBox.left,
                      top: smallBox.top,
                      right: 0.15,
                      bottom: smallBox.bottom,
                    ),
                  ),
                  OcrToken(
                    text: 'leo',
                    box: NormalizedRect(
                      left: 0.15,
                      top: smallBox.top,
                      right: smallBox.right,
                      bottom: smallBox.bottom,
                    ),
                  ),
                ],
              ),
              OcrTextLine(
                text: 'Panthera leo',
                box: largeBox,
                tokens: [
                  OcrToken(
                    text: 'Panthera',
                    box: NormalizedRect(
                      left: largeBox.left,
                      top: largeBox.top,
                      right: 0.3,
                      bottom: largeBox.bottom,
                    ),
                  ),
                  OcrToken(
                    text: 'leo',
                    box: NormalizedRect(
                      left: 0.3,
                      top: largeBox.top,
                      right: largeBox.right,
                      bottom: largeBox.bottom,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ],
      );

      final candidates = LatinNameExtractor.extract(
        frame,
        binomialsOnly: true,
      );

      expect(candidates.length, 1);
      expect(candidates.single.box, largeBox);
    });

    test('caps candidates at 80 prioritizing trinomial > binomial > abbrev > suffix > other',
        () {
      final lines = <String>[];
      // 45 non-suffix uninomials (each unique 5-char capitalized Latin-like word)
      for (var i = 0; i < 45; i++) {
        final suffix = String.fromCharCode(97 + (i % 26)) +
            String.fromCharCode(97 + ((i ~/ 26) % 26));
        lines.add('Xeno$suffix');
      }
      // 20 strong-suffix uninomials
      for (var i = 0; i < 20; i++) {
        final stem = String.fromCharCode(97 + (i % 26)) +
            String.fromCharCode(97 + ((i ~/ 26) % 26));
        lines.add('Taxo${stem}idae');
      }
      // 15 abbreviated binomials
      for (var i = 0; i < 15; i++) {
        final stem = String.fromCharCode(97 + (i % 26)) +
            String.fromCharCode(97 + ((i ~/ 26) % 26));
        lines.add('Z. epith$stem');
      }
      // 15 binomials (each also yields a uninomial)
      for (var i = 0; i < 15; i++) {
        final stem = String.fromCharCode(97 + (i % 26)) +
            String.fromCharCode(97 + ((i ~/ 26) % 26));
        lines.add('Gen$stem spec$stem');
      }
      // 5 trinomials (each also yields binomial + uninomial)
      for (var i = 0; i < 5; i++) {
        final stem = String.fromCharCode(97 + i);
        lines.add('Trigen$stem spec$stem sub$stem');
      }

      final frame = _frameFromLines([lines]);
      final candidates = LatinNameExtractor.extract(
        frame,
        binomialsOnly: false,
      );

      expect(candidates.length, 80);

      // All 5 trinomials, all 20 binomials (15 + 5 from trinomials), all 15
      // abbreviated binomials, and all 20 strong-suffix uninomials = 60 must be
      // retained ahead of the remaining 20 plain uninomials.
      expect(
        candidates.where((c) => c.kind == ScanCandidateKind.trinomial).length,
        5,
      );
      expect(
        candidates.where((c) => c.kind == ScanCandidateKind.binomial).length,
        20,
      );
      expect(
        candidates
            .where((c) => c.kind == ScanCandidateKind.abbreviatedBinomial)
            .length,
        15,
      );
      expect(
        candidates
            .where(
              (c) =>
                  c.kind == ScanCandidateKind.uninomial &&
                  c.hasStrongTaxonomicSuffix,
            )
            .length,
        20,
      );
      expect(
        candidates
            .where(
              (c) =>
                  c.kind == ScanCandidateKind.uninomial &&
                  !c.hasStrongTaxonomicSuffix,
            )
            .length,
        20,
      );
    });
  });
}
