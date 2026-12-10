import 'dart:math' as math;

import 'ocr_models.dart';

/// Tracks confirmed and transient OCR taxon hits across camera frames with
/// hysteresis, box smoothing, post-SQLite span subsumption, exit hold, freeze
/// mode, and stable `firstSeenMs` tray ordering.
class ScanSessionTracker {
  ScanSessionTracker({
    this.holdDurationMs = 2200,
    this.uninomialMinHits = 2,
    this.fuzzyMinHits = 2,
    this.hitWindowMs = 1500,
    this.boxSmoothingAlpha = 0.55,
  });

  final int holdDurationMs;
  final int uninomialMinHits;
  final int fuzzyMinHits;
  final int hitWindowMs;
  final double boxSmoothingAlpha;

  bool _isFrozen = false;
  final Set<String> _knownGenera = <String>{};
  final Map<int, _TrackedEntry> _entries = <int, _TrackedEntry>{};

  bool get isFrozen => _isFrozen;

  void setFrozen(bool frozen) {
    _isFrozen = frozen;
  }

  Set<String> get knownGenera => Set<String>.unmodifiable(_knownGenera);

  List<TrackedScannedTaxon> get currentResults {
    final visible = <_TrackedEntry>[
      for (final entry in _entries.values)
        if (entry.isVisible) entry,
    ]..sort((a, b) {
        final timeDiff = a.firstSeenMs.compareTo(b.firstSeenMs);
        if (timeDiff != 0) return timeDiff;
        return a.match.taxId.compareTo(b.match.taxId);
      });

    return List<TrackedScannedTaxon>.unmodifiable([
      for (final entry in visible)
        TrackedScannedTaxon(
          match: entry.match,
          box: entry.box,
          isCurrentlyInFrame: entry.isCurrentlyInFrame,
          hitCount: entry.hitCount,
          firstSeenMs: entry.firstSeenMs,
          lastSeenMs: entry.lastSeenMs,
        ),
    ]);
  }

  List<TrackedScannedTaxon> updateWithFrameResults({
    required int timestampMs,
    required List<ScanCandidate> candidates,
    required List<ScannedTaxonMatch> matches,
    required bool binomialsOnly,
  }) {
    if (_isFrozen) {
      return currentResults;
    }

    final candidateByKey = _indexBestCandidates(candidates);
    final paired = <_MatchedCandidate>[];
    for (final match in matches) {
      final candidate = candidateByKey[match.candidateKey];
      if (candidate == null) continue;
      paired.add(_MatchedCandidate(match: match, candidate: candidate));
    }

    // Collect matched binomial/trinomial spans and their genera for post-SQLite
    // subsumption of redundant uninomial matches.
    final multiWordSpans = <_MultiWordSpan>[];
    for (final item in paired) {
      final kind = item.candidate.kind;
      if (kind == ScanCandidateKind.binomial ||
          kind == ScanCandidateKind.trinomial) {
        final genus = _firstWordOf(item.match.scientificName);
        if (genus != null) {
          multiWordSpans.add(
            _MultiWordSpan(
              genusLower: _stripBrackets(genus).toLowerCase(),
              box: item.candidate.box,
            ),
          );
        }
      }
    }

    // Filter out suppressed uninomials and deduplicate by taxId (preferring
    // exact over fuzzy, higher-specificity candidate kind, and larger box).
    final bestByTaxId = <int, _MatchedCandidate>{};
    for (final item in paired) {
      final kind = item.candidate.kind;
      if (kind == ScanCandidateKind.uninomial) {
        if (binomialsOnly) {
          continue;
        }
        final uniNameLower =
            _stripBrackets(item.match.scientificName).toLowerCase();
        var subsumed = false;
        for (final span in multiWordSpans) {
          if (uniNameLower == span.genusLower &&
              _overlapsSignificantlyInside(item.candidate.box, span.box)) {
            _recordGenus(span.genusLower);
            subsumed = true;
            break;
          }
        }
        if (subsumed) {
          continue;
        }
      }

      final existing = bestByTaxId[item.match.taxId];
      if (existing == null || _isBetterMatch(item, existing)) {
        bestByTaxId[item.match.taxId] = item;
      }
    }

    // Update matched entries.
    for (final item in bestByTaxId.values) {
      final match = item.match;
      final candidate = item.candidate;
      final taxId = match.taxId;
      final minHits = _requiredHitsFor(candidate, match);

      final existing = _entries[taxId];
      if (existing == null) {
        final becomesVisible = 1 >= minHits;
        final entry = _TrackedEntry(
          match: match,
          box: candidate.box,
          isVisible: becomesVisible,
          isCurrentlyInFrame: true,
          hitCount: 1,
          firstSeenMs: becomesVisible ? timestampMs : 0,
          lastSeenMs: becomesVisible ? timestampMs : 0,
          lastHitMs: timestampMs,
        );
        _entries[taxId] = entry;
        if (becomesVisible) {
          _maybeRecordConfirmedGenus(candidate, match);
        }
      } else {
        final withinWindow = (timestampMs - existing.lastHitMs) <= hitWindowMs;
        final nextHits = withinWindow ? existing.hitCount + 1 : 1;
        final wasVisible = existing.isVisible;
        final nowVisible = wasVisible || nextHits >= minHits;

        final NormalizedRect smoothedBox;
        if (wasVisible && existing.box != null) {
          smoothedBox = NormalizedRect.lerp(
            existing.box!,
            candidate.box,
            boxSmoothingAlpha,
          );
        } else {
          smoothedBox = candidate.box;
        }

        existing.match = match;
        existing.box = smoothedBox;
        existing.hitCount = nextHits;
        existing.lastHitMs = timestampMs;
        existing.isCurrentlyInFrame = true;

        if (!wasVisible && nowVisible) {
          existing.isVisible = true;
          existing.firstSeenMs = timestampMs;
          existing.lastSeenMs = timestampMs;
        } else if (nowVisible) {
          existing.lastSeenMs = timestampMs;
        }

        if (nowVisible) {
          _maybeRecordConfirmedGenus(candidate, match);
        }
      }
    }

    // Hold or prune entries not matched in this frame.
    final toRemove = <int>[];
    for (final entry in _entries.entries) {
      final taxId = entry.key;
      if (bestByTaxId.containsKey(taxId)) continue;
      final tracked = entry.value;
      if (tracked.isVisible) {
        if ((timestampMs - tracked.lastSeenMs) > holdDurationMs) {
          toRemove.add(taxId);
        } else {
          tracked.isCurrentlyInFrame = false;
          tracked.box = null;
        }
      } else {
        if ((timestampMs - tracked.lastHitMs) > hitWindowMs) {
          toRemove.add(taxId);
        }
      }
    }
    for (final taxId in toRemove) {
      _entries.remove(taxId);
    }

    return currentResults;
  }

  void clear() {
    _entries.clear();
    _knownGenera.clear();
  }

  int _requiredHitsFor(ScanCandidate candidate, ScannedTaxonMatch match) {
    final needsUninomialConfirm = candidate.kind == ScanCandidateKind.uninomial &&
        !candidate.hasStrongTaxonomicSuffix;
    final needsFuzzyConfirm = match.isFuzzyMatch;
    if (!needsUninomialConfirm && !needsFuzzyConfirm) return 1;
    var required = 1;
    if (needsUninomialConfirm) {
      required = math.max(required, uninomialMinHits);
    }
    if (needsFuzzyConfirm) {
      required = math.max(required, fuzzyMinHits);
    }
    return math.max(1, required);
  }

  void _maybeRecordConfirmedGenus(
    ScanCandidate candidate,
    ScannedTaxonMatch match,
  ) {
    final kind = candidate.kind;
    final isMultiWordTaxon = kind == ScanCandidateKind.binomial ||
        kind == ScanCandidateKind.trinomial ||
        kind == ScanCandidateKind.abbreviatedBinomial;
    final isGenusRank = match.rank.trim().toLowerCase() == 'genus';
    if (!isMultiWordTaxon && !isGenusRank) return;

    final firstWord = _firstWordOf(match.scientificName);
    if (firstWord == null) return;
    _recordGenus(firstWord);
  }

  void _recordGenus(String rawWord) {
    final stripped = _stripBrackets(rawWord.trim());
    if (stripped.length < 3) return;
    final normalized =
        '${stripped[0].toUpperCase()}${stripped.substring(1).toLowerCase()}';
    if (RegExp(r'^[A-Z][a-z]{2,}$').hasMatch(normalized)) {
      _knownGenera.add(normalized);
    }
  }

  static Map<String, ScanCandidate> _indexBestCandidates(
    List<ScanCandidate> candidates,
  ) {
    final map = <String, ScanCandidate>{};
    for (final c in candidates) {
      final existing = map[c.candidateKey];
      if (existing == null || _isBetterCandidate(c, existing)) {
        map[c.candidateKey] = c;
      }
    }
    return map;
  }

  static bool _isBetterCandidate(ScanCandidate a, ScanCandidate b) {
    final kindDiff = a.kind.index.compareTo(b.kind.index);
    if (kindDiff != 0) return kindDiff < 0;
    return a.box.area > b.box.area;
  }

  static bool _isBetterMatch(_MatchedCandidate a, _MatchedCandidate b) {
    if (a.match.isFuzzyMatch != b.match.isFuzzyMatch) {
      return !a.match.isFuzzyMatch;
    }
    return _isBetterCandidate(a.candidate, b.candidate);
  }

  static bool _overlapsSignificantlyInside(
    NormalizedRect inner,
    NormalizedRect outer,
  ) {
    if (inner.isEmpty && outer.isEmpty) {
      return inner == outer;
    }
    if (inner.isEmpty || outer.isEmpty) return false;

    final left = math.max(inner.left, outer.left);
    final top = math.max(inner.top, outer.top);
    final right = math.min(inner.right, outer.right);
    final bottom = math.min(inner.bottom, outer.bottom);
    if (right <= left || bottom <= top) return false;

    final interArea = (right - left) * (bottom - top);
    return (interArea / inner.area) >= 0.5;
  }

  static String? _firstWordOf(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return null;
    final spaceIdx = trimmed.indexOf(RegExp(r'\s+'));
    return spaceIdx < 0 ? trimmed : trimmed.substring(0, spaceIdx);
  }

  static String _stripBrackets(String word) {
    if (word.length >= 2 && word.startsWith('[') && word.endsWith(']')) {
      return word.substring(1, word.length - 1);
    }
    return word;
  }
}

class _TrackedEntry {
  _TrackedEntry({
    required this.match,
    required this.box,
    required this.isVisible,
    required this.isCurrentlyInFrame,
    required this.hitCount,
    required this.firstSeenMs,
    required this.lastSeenMs,
    required this.lastHitMs,
  });

  ScannedTaxonMatch match;
  NormalizedRect? box;
  bool isVisible;
  bool isCurrentlyInFrame;
  int hitCount;
  int firstSeenMs;
  int lastSeenMs;
  int lastHitMs;
}

class _MatchedCandidate {
  const _MatchedCandidate({
    required this.match,
    required this.candidate,
  });

  final ScannedTaxonMatch match;
  final ScanCandidate candidate;
}

class _MultiWordSpan {
  const _MultiWordSpan({
    required this.genusLower,
    required this.box,
  });

  final String genusLower;
  final NormalizedRect box;
}
