import 'package:flutter_test/flutter_test.dart';
import 'package:ncbi_taxonomy_explorer/scanner/ocr_models.dart';
import 'package:ncbi_taxonomy_explorer/scanner/scan_session_tracker.dart';

ScanCandidate _cand(
  String text,
  ScanCandidateKind kind,
  NormalizedRect box, {
  bool strongSuffix = false,
}) {
  return ScanCandidate(
    candidateKey: text.toLowerCase(),
    lookupText: text,
    rawText: text,
    kind: kind,
    box: box,
    hasStrongTaxonomicSuffix: strongSuffix,
  );
}

ScannedTaxonMatch _match(
  String candidateKey, {
  required int taxId,
  required String scientificName,
  required String rank,
  bool isFuzzyMatch = false,
}) {
  return ScannedTaxonMatch(
    candidateKey: candidateKey.toLowerCase(),
    taxId: taxId,
    matchedName: scientificName,
    nameClass: 'scientific name',
    scientificName: scientificName,
    rank: rank,
    isFuzzyMatch: isFuzzyMatch,
  );
}

void main() {
  final rectA = NormalizedRect(left: 0.1, top: 0.1, right: 0.4, bottom: 0.2);
  final rectB = NormalizedRect(left: 0.1, top: 0.5, right: 0.4, bottom: 0.6);

  group('ScanSessionTracker - hysteresis and immediate visibility', () {
    test('binomial, trinomial, abbrev, and strong-suffix uninomial appear immediately',
        () {
      final tracker = ScanSessionTracker();
      final results = tracker.updateWithFrameResults(
        timestampMs: 100,
        binomialsOnly: false,
        candidates: [
          _cand('Panthera leo', ScanCandidateKind.binomial, rectA),
          _cand(
            'Felidae',
            ScanCandidateKind.uninomial,
            rectB,
            strongSuffix: true,
          ),
        ],
        matches: [
          _match(
            'panthera leo',
            taxId: 9689,
            scientificName: 'Panthera leo',
            rank: 'species',
          ),
          _match(
            'felidae',
            taxId: 9681,
            scientificName: 'Felidae',
            rank: 'family',
          ),
        ],
      );

      expect(results.length, 2);
      expect(results.map((r) => r.match.taxId), containsAll([9689, 9681]));
      expect(tracker.knownGenera, contains('Panthera'));
      expect(tracker.knownGenera, isNot(contains('Felidae')));
    });

    test('non-suffix uninomial and fuzzy matches require 2 hits within hitWindowMs',
        () {
      final tracker = ScanSessionTracker(
        uninomialMinHits: 2,
        fuzzyMinHits: 2,
        hitWindowMs: 1500,
      );

      final uniCand = _cand('Panthera', ScanCandidateKind.uninomial, rectA);
      final uniMatch = _match(
        'panthera',
        taxId: 9688,
        scientificName: 'Panthera',
        rank: 'genus',
      );
      final fuzzyBinCand =
          _cand('Acinonyx jubtus', ScanCandidateKind.binomial, rectB);
      final fuzzyBinMatch = _match(
        'acinonyx jubtus',
        taxId: 32536,
        scientificName: 'Acinonyx jubatus',
        rank: 'species',
        isFuzzyMatch: true,
      );

      // Frame 1 at t=100: 1st hit should NOT be visible yet.
      var res = tracker.updateWithFrameResults(
        timestampMs: 100,
        binomialsOnly: false,
        candidates: [uniCand, fuzzyBinCand],
        matches: [uniMatch, fuzzyBinMatch],
      );
      expect(res, isEmpty);
      expect(tracker.knownGenera, isEmpty);

      // Frame 2 at t=1700 (> hitWindowMs): resets count to 1, still invisible.
      res = tracker.updateWithFrameResults(
        timestampMs: 1700,
        binomialsOnly: false,
        candidates: [uniCand, fuzzyBinCand],
        matches: [uniMatch, fuzzyBinMatch],
      );
      expect(res, isEmpty);

      // Frame 3 at t=2000 (within 1500ms of 1700): 2nd hit -> visible!
      res = tracker.updateWithFrameResults(
        timestampMs: 2000,
        binomialsOnly: false,
        candidates: [uniCand, fuzzyBinCand],
        matches: [uniMatch, fuzzyBinMatch],
      );
      expect(res.length, 2);
      expect(res.every((r) => r.hitCount == 2), isTrue);
      expect(res.every((r) => r.firstSeenMs == 2000), isTrue);
      expect(tracker.knownGenera, containsAll(['Panthera', 'Acinonyx']));
    });
  });

  group('ScanSessionTracker - post-SQLite span subsumption', () {
    test('suppresses overlapping uninomial genus when binomial matches and records genus',
        () {
      final tracker = ScanSessionTracker();
      final boxPantheraLeo = NormalizedRect(
        left: 0.1,
        top: 0.1,
        right: 0.5,
        bottom: 0.2,
      );
      final boxPantheraOverlap = NormalizedRect(
        left: 0.1,
        top: 0.1,
        right: 0.3,
        bottom: 0.2,
      );
      final boxPantheraSeparate = NormalizedRect(
        left: 0.1,
        top: 0.7,
        right: 0.3,
        bottom: 0.8,
      );

      // Overlapping uninomial is suppressed immediately even over multiple hits.
      for (final ts in [100, 300]) {
        final res = tracker.updateWithFrameResults(
          timestampMs: ts,
          binomialsOnly: false,
          candidates: [
            _cand('Panthera leo', ScanCandidateKind.binomial, boxPantheraLeo),
            _cand('Panthera', ScanCandidateKind.uninomial, boxPantheraOverlap),
          ],
          matches: [
            _match(
              'panthera leo',
              taxId: 9689,
              scientificName: 'Panthera leo',
              rank: 'species',
            ),
            _match(
              'panthera',
              taxId: 9688,
              scientificName: 'Panthera',
              rank: 'genus',
            ),
          ],
        );

        expect(res.length, 1);
        expect(res.single.match.taxId, 9689);
      }
      expect(tracker.knownGenera, contains('Panthera'));

      // Non-overlapping uninomial in a disjoint box is NOT subsumed.
      for (final ts in [500, 700]) {
        tracker.updateWithFrameResults(
          timestampMs: ts,
          binomialsOnly: false,
          candidates: [
            _cand('Panthera leo', ScanCandidateKind.binomial, boxPantheraLeo),
            _cand('Panthera', ScanCandidateKind.uninomial, boxPantheraSeparate),
          ],
          matches: [
            _match(
              'panthera leo',
              taxId: 9689,
              scientificName: 'Panthera leo',
              rank: 'species',
            ),
            _match(
              'panthera',
              taxId: 9688,
              scientificName: 'Panthera',
              rank: 'genus',
            ),
          ],
        );
      }
      expect(tracker.currentResults.map((r) => r.match.taxId), contains(9688));
    });

    test('binomialsOnly suppresses uninomial matches', () {
      final tracker = ScanSessionTracker();
      final res = tracker.updateWithFrameResults(
        timestampMs: 100,
        binomialsOnly: true,
        candidates: [
          _cand('Felidae', ScanCandidateKind.uninomial, rectA, strongSuffix: true),
          _cand('Panthera leo', ScanCandidateKind.binomial, rectB),
        ],
        matches: [
          _match(
            'felidae',
            taxId: 9681,
            scientificName: 'Felidae',
            rank: 'family',
          ),
          _match(
            'panthera leo',
            taxId: 9689,
            scientificName: 'Panthera leo',
            rank: 'species',
          ),
        ],
      );

      expect(res.length, 1);
      expect(res.single.match.taxId, 9689);
    });
  });

  group('ScanSessionTracker - smoothing, exit hold, freeze, ordering, clear', () {
    test('smooths bounding boxes across consecutive visible frames', () {
      final tracker = ScanSessionTracker(boxSmoothingAlpha: 0.5);
      final box1 = NormalizedRect(left: 0.1, top: 0.1, right: 0.3, bottom: 0.2);
      final box2 = NormalizedRect(left: 0.3, top: 0.2, right: 0.5, bottom: 0.3);

      tracker.updateWithFrameResults(
        timestampMs: 100,
        binomialsOnly: false,
        candidates: [_cand('Panthera leo', ScanCandidateKind.binomial, box1)],
        matches: [
          _match(
            'panthera leo',
            taxId: 9689,
            scientificName: 'Panthera leo',
            rank: 'species',
          ),
        ],
      );

      final res2 = tracker.updateWithFrameResults(
        timestampMs: 200,
        binomialsOnly: false,
        candidates: [_cand('Panthera leo', ScanCandidateKind.binomial, box2)],
        matches: [
          _match(
            'panthera leo',
            taxId: 9689,
            scientificName: 'Panthera leo',
            rank: 'species',
          ),
        ],
      );

      expect(res2.single.box, NormalizedRect.lerp(box1, box2, 0.5));
    });

    test('holds absent items for 2.2s with null box and prunes after 2.2s', () {
      final tracker = ScanSessionTracker(holdDurationMs: 2200);
      tracker.updateWithFrameResults(
        timestampMs: 1000,
        binomialsOnly: false,
        candidates: [_cand('Panthera leo', ScanCandidateKind.binomial, rectA)],
        matches: [
          _match(
            'panthera leo',
            taxId: 9689,
            scientificName: 'Panthera leo',
            rank: 'species',
          ),
        ],
      );

      // Still held at exactly 1000 + 2200 = 3200ms
      var res = tracker.updateWithFrameResults(
        timestampMs: 3200,
        binomialsOnly: false,
        candidates: const [],
        matches: const [],
      );
      expect(res.length, 1);
      expect(res.single.isCurrentlyInFrame, isFalse);
      expect(res.single.box, isNull);
      expect(res.single.lastSeenMs, 1000);

      // Pruned at 3201ms (> 2200ms)
      res = tracker.updateWithFrameResults(
        timestampMs: 3201,
        binomialsOnly: false,
        candidates: const [],
        matches: const [],
      );
      expect(res, isEmpty);
    });

    test('freeze preserves currentResults without dropping or mutating', () {
      final tracker = ScanSessionTracker(holdDurationMs: 2200);
      tracker.updateWithFrameResults(
        timestampMs: 1000,
        binomialsOnly: false,
        candidates: [_cand('Panthera leo', ScanCandidateKind.binomial, rectA)],
        matches: [
          _match(
            'panthera leo',
            taxId: 9689,
            scientificName: 'Panthera leo',
            rank: 'species',
          ),
        ],
      );

      tracker.setFrozen(true);
      expect(tracker.isFrozen, isTrue);

      final resFrozen = tracker.updateWithFrameResults(
        timestampMs: 10000,
        binomialsOnly: false,
        candidates: const [],
        matches: const [],
      );
      expect(resFrozen.length, 1);
      expect(resFrozen.single.isCurrentlyInFrame, isTrue);
      expect(resFrozen.single.box, rectA);

      tracker.setFrozen(false);
      expect(tracker.isFrozen, isFalse);

      // Now expired since lastSeenMs was still 1000
      final resUnfrozen = tracker.updateWithFrameResults(
        timestampMs: 10000,
        binomialsOnly: false,
        candidates: const [],
        matches: const [],
      );
      expect(resUnfrozen, isEmpty);
    });

    test('maintains stable firstSeenMs ascending order (tie-break taxId)', () {
      final tracker = ScanSessionTracker();
      // Frame 1 at t=100: Panthera leo (taxId 9689) becomes visible immediately;
      // Felis (taxId 9682, smaller taxId!) only gets hit 1 of 2.
      tracker.updateWithFrameResults(
        timestampMs: 100,
        binomialsOnly: false,
        candidates: [
          _cand('Panthera leo', ScanCandidateKind.binomial, rectA),
          _cand('Felis', ScanCandidateKind.uninomial, rectB),
        ],
        matches: [
          _match(
            'panthera leo',
            taxId: 9689,
            scientificName: 'Panthera leo',
            rank: 'species',
          ),
          _match(
            'felis',
            taxId: 9682,
            scientificName: 'Felis',
            rank: 'genus',
          ),
        ],
      );

      // Frame 2 at t=300: Felis gets hit 2 -> becomes visible with firstSeenMs=300,
      // and also two new binomials appear at t=300 with different taxIds.
      final res = tracker.updateWithFrameResults(
        timestampMs: 300,
        binomialsOnly: false,
        candidates: [
          _cand('Panthera leo', ScanCandidateKind.binomial, rectA),
          _cand('Felis', ScanCandidateKind.uninomial, rectB),
          _cand('Homo sapiens', ScanCandidateKind.binomial, rectB),
          _cand('Canis lupus', ScanCandidateKind.binomial, rectB),
        ],
        matches: [
          _match(
            'panthera leo',
            taxId: 9689,
            scientificName: 'Panthera leo',
            rank: 'species',
          ),
          _match(
            'felis',
            taxId: 9682,
            scientificName: 'Felis',
            rank: 'genus',
          ),
          _match(
            'homo sapiens',
            taxId: 9606,
            scientificName: 'Homo sapiens',
            rank: 'species',
          ),
          _match(
            'canis lupus',
            taxId: 9612,
            scientificName: 'Canis lupus',
            rank: 'species',
          ),
        ],
      );

      // Panthera leo (firstSeenMs=100) MUST remain first; at t=300, tie-break
      // taxId ascending orders 9606 < 9612 < 9682.
      expect(
        res.map((r) => r.match.taxId).toList(),
        [9689, 9606, 9612, 9682],
      );
    });

    test('clear() resets all tracked entries and knownGenera', () {
      final tracker = ScanSessionTracker();
      tracker.updateWithFrameResults(
        timestampMs: 100,
        binomialsOnly: false,
        candidates: [_cand('Panthera leo', ScanCandidateKind.binomial, rectA)],
        matches: [
          _match(
            'panthera leo',
            taxId: 9689,
            scientificName: 'Panthera leo',
            rank: 'species',
          ),
        ],
      );

      expect(tracker.currentResults, isNotEmpty);
      expect(tracker.knownGenera, isNotEmpty);

      tracker.clear();

      expect(tracker.currentResults, isEmpty);
      expect(tracker.knownGenera, isEmpty);
    });
  });
}
