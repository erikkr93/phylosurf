import 'dart:math' as math;

/// Axis-aligned normalized bounding box in `[0.0, 1.0]` preview coordinates.
class NormalizedRect {
  factory NormalizedRect({
    required double left,
    required double top,
    required double right,
    required double bottom,
  }) {
    final l = left.isFinite ? left.clamp(0.0, 1.0).toDouble() : 0.0;
    final t = top.isFinite ? top.clamp(0.0, 1.0).toDouble() : 0.0;
    final rRaw = right.isFinite ? right.clamp(0.0, 1.0).toDouble() : l;
    final bRaw = bottom.isFinite ? bottom.clamp(0.0, 1.0).toDouble() : t;
    return NormalizedRect._(
      left: l,
      top: t,
      right: math.max(l, rRaw),
      bottom: math.max(t, bRaw),
    );
  }

  const NormalizedRect._({
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
  });

  factory NormalizedRect.fromMap(Map<Object?, Object?> map) {
    double readNum(String key) {
      final value = map[key];
      return value is num ? value.toDouble() : 0.0;
    }

    return NormalizedRect(
      left: readNum('left'),
      top: readNum('top'),
      right: readNum('right'),
      bottom: readNum('bottom'),
    );
  }

  static const NormalizedRect zero = NormalizedRect._(
    left: 0.0,
    top: 0.0,
    right: 0.0,
    bottom: 0.0,
  );

  final double left;
  final double top;
  final double right;
  final double bottom;

  double get width => right - left;
  double get height => bottom - top;
  double get centerX => (left + right) * 0.5;
  double get centerY => (top + bottom) * 0.5;
  double get area => width * height;
  bool get isEmpty => width <= 0.0 || height <= 0.0;

  NormalizedRect union(NormalizedRect other) {
    return NormalizedRect(
      left: math.min(left, other.left),
      top: math.min(top, other.top),
      right: math.max(right, other.right),
      bottom: math.max(bottom, other.bottom),
    );
  }

  static NormalizedRect lerp(NormalizedRect a, NormalizedRect b, double t) {
    final clampedT = t.clamp(0.0, 1.0).toDouble();
    return NormalizedRect(
      left: a.left + (b.left - a.left) * clampedT,
      top: a.top + (b.top - a.top) * clampedT,
      right: a.right + (b.right - a.right) * clampedT,
      bottom: a.bottom + (b.bottom - a.bottom) * clampedT,
    );
  }

  bool containsPoint(double x, double y) {
    return x >= left && x <= right && y >= top && y <= bottom;
  }

  Map<String, Object?> toMap() => <String, Object?>{
        'left': left,
        'top': top,
        'right': right,
        'bottom': bottom,
      };

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is NormalizedRect &&
            left == other.left &&
            top == other.top &&
            right == other.right &&
            bottom == other.bottom;
  }

  @override
  int get hashCode => Object.hash(left, top, right, bottom);
}

class OcrToken {
  const OcrToken({
    required this.text,
    required this.box,
  });

  factory OcrToken.fromMap(Map<Object?, Object?> map) {
    final rawBox = map['box'];
    return OcrToken(
      text: (map['text'] as String?) ?? '',
      box: rawBox is Map<Object?, Object?>
          ? NormalizedRect.fromMap(rawBox)
          : NormalizedRect.zero,
    );
  }

  final String text;
  final NormalizedRect box;

  Map<String, Object?> toMap() => <String, Object?>{
        'text': text,
        'box': box.toMap(),
      };
}

class OcrTextLine {
  const OcrTextLine({
    required this.text,
    required this.box,
    required this.tokens,
  });

  factory OcrTextLine.fromMap(Map<Object?, Object?> map) {
    final rawBox = map['box'];
    final rawTokens = map['tokens'];
    final tokens = <OcrToken>[];
    if (rawTokens is List) {
      for (final item in rawTokens) {
        if (item is Map<Object?, Object?>) {
          tokens.add(OcrToken.fromMap(item));
        }
      }
    }
    return OcrTextLine(
      text: (map['text'] as String?) ?? '',
      box: rawBox is Map<Object?, Object?>
          ? NormalizedRect.fromMap(rawBox)
          : NormalizedRect.zero,
      tokens: List<OcrToken>.unmodifiable(tokens),
    );
  }

  final String text;
  final NormalizedRect box;
  final List<OcrToken> tokens;

  Map<String, Object?> toMap() => <String, Object?>{
        'text': text,
        'box': box.toMap(),
        'tokens': tokens.map((t) => t.toMap()).toList(growable: false),
      };
}

class OcrTextBlock {
  const OcrTextBlock({
    required this.text,
    required this.box,
    required this.lines,
  });

  factory OcrTextBlock.fromMap(Map<Object?, Object?> map) {
    final rawBox = map['box'];
    final rawLines = map['lines'];
    final lines = <OcrTextLine>[];
    if (rawLines is List) {
      for (final item in rawLines) {
        if (item is Map<Object?, Object?>) {
          lines.add(OcrTextLine.fromMap(item));
        }
      }
    }
    return OcrTextBlock(
      text: (map['text'] as String?) ?? '',
      box: rawBox is Map<Object?, Object?>
          ? NormalizedRect.fromMap(rawBox)
          : NormalizedRect.zero,
      lines: List<OcrTextLine>.unmodifiable(lines),
    );
  }

  final String text;
  final NormalizedRect box;
  final List<OcrTextLine> lines;

  Map<String, Object?> toMap() => <String, Object?>{
        'text': text,
        'box': box.toMap(),
        'lines': lines.map((l) => l.toMap()).toList(growable: false),
      };
}

class OcrFrame {
  const OcrFrame({
    required this.timestampMs,
    required this.blocks,
  });

  factory OcrFrame.fromMap(Map<Object?, Object?> map) {
    final rawTimestamp = map['timestampMs'];
    final timestampMs = rawTimestamp is num ? rawTimestamp.toInt() : 0;
    final rawBlocks = map['blocks'];
    final blocks = <OcrTextBlock>[];
    if (rawBlocks is List) {
      for (final item in rawBlocks) {
        if (item is Map<Object?, Object?>) {
          blocks.add(OcrTextBlock.fromMap(item));
        }
      }
    }
    return OcrFrame(
      timestampMs: timestampMs,
      blocks: List<OcrTextBlock>.unmodifiable(blocks),
    );
  }

  final int timestampMs;
  final List<OcrTextBlock> blocks;

  Map<String, Object?> toMap() => <String, Object?>{
        'timestampMs': timestampMs,
        'blocks': blocks.map((b) => b.toMap()).toList(growable: false),
      };
}

enum ScanCandidateKind {
  trinomial,
  binomial,
  abbreviatedBinomial,
  uninomial,
}

class ScanCandidate {
  const ScanCandidate({
    required this.candidateKey,
    required this.lookupText,
    required this.rawText,
    required this.kind,
    required this.box,
    this.abbreviatedInitial,
    this.abbreviatedEpithet,
    this.hasStrongTaxonomicSuffix = false,
  });

  final String candidateKey;
  final String lookupText;
  final String rawText;
  final ScanCandidateKind kind;
  final NormalizedRect box;
  final String? abbreviatedInitial;
  final String? abbreviatedEpithet;
  final bool hasStrongTaxonomicSuffix;

  ScanLookupQuery toLookupQuery() => ScanLookupQuery(
        candidateKey: candidateKey,
        text: lookupText,
        kind: kind,
      );
}

class ScanLookupQuery {
  const ScanLookupQuery({
    required this.candidateKey,
    required this.text,
    required this.kind,
  });

  factory ScanLookupQuery.fromWire(List<Object?> raw) {
    final kindIndex = raw[2] as int;
    return ScanLookupQuery(
      candidateKey: raw[0] as String,
      text: raw[1] as String,
      kind: ScanCandidateKind.values[kindIndex],
    );
  }

  final String candidateKey;
  final String text;
  final ScanCandidateKind kind;

  List<Object?> toWire() => <Object?>[
        candidateKey,
        text,
        kind.index,
      ];

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is ScanLookupQuery &&
            candidateKey == other.candidateKey &&
            text == other.text &&
            kind == other.kind;
  }

  @override
  int get hashCode => Object.hash(candidateKey, text, kind);
}

class ScannedTaxonMatch {
  const ScannedTaxonMatch({
    required this.candidateKey,
    required this.taxId,
    required this.matchedName,
    required this.nameClass,
    required this.scientificName,
    required this.rank,
    this.parentName,
    this.disambiguatingClade,
    this.isFuzzyMatch = false,
  });

  factory ScannedTaxonMatch.fromWire(List<Object?> raw) {
    return ScannedTaxonMatch(
      candidateKey: raw[0] as String,
      taxId: raw[1] as int,
      matchedName: raw[2] as String,
      nameClass: raw[3] as String,
      scientificName: raw[4] as String,
      rank: raw[5] as String,
      parentName: raw[6] as String?,
      disambiguatingClade: raw[7] as String?,
      isFuzzyMatch: raw[8] as bool,
    );
  }

  final String candidateKey;
  final int taxId;
  final String matchedName;
  final String nameClass;
  final String scientificName;
  final String rank;
  final String? parentName;
  final String? disambiguatingClade;
  final bool isFuzzyMatch;

  ScannedTaxonMatch copyWith({
    String? disambiguatingClade,
  }) {
    return ScannedTaxonMatch(
      candidateKey: candidateKey,
      taxId: taxId,
      matchedName: matchedName,
      nameClass: nameClass,
      scientificName: scientificName,
      rank: rank,
      parentName: parentName,
      disambiguatingClade: disambiguatingClade ?? this.disambiguatingClade,
      isFuzzyMatch: isFuzzyMatch,
    );
  }

  List<Object?> toWire() => <Object?>[
        candidateKey,
        taxId,
        matchedName,
        nameClass,
        scientificName,
        rank,
        parentName,
        disambiguatingClade,
        isFuzzyMatch,
      ];

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is ScannedTaxonMatch &&
            candidateKey == other.candidateKey &&
            taxId == other.taxId &&
            matchedName == other.matchedName &&
            nameClass == other.nameClass &&
            scientificName == other.scientificName &&
            rank == other.rank &&
            parentName == other.parentName &&
            disambiguatingClade == other.disambiguatingClade &&
            isFuzzyMatch == other.isFuzzyMatch;
  }

  @override
  int get hashCode => Object.hash(
        candidateKey,
        taxId,
        matchedName,
        nameClass,
        scientificName,
        rank,
        parentName,
        disambiguatingClade,
        isFuzzyMatch,
      );
}

class TrackedScannedTaxon {
  const TrackedScannedTaxon({
    required this.match,
    required this.box,
    required this.isCurrentlyInFrame,
    required this.hitCount,
    required this.firstSeenMs,
    required this.lastSeenMs,
  });

  final ScannedTaxonMatch match;
  final NormalizedRect? box;
  final bool isCurrentlyInFrame;
  final int hitCount;
  final int firstSeenMs;
  final int lastSeenMs;
}

enum CameraPermissionState {
  granted,
  denied,
  permanentlyDenied,
  unavailable,
}

class ScannerSelection {
  const ScannerSelection({
    required this.taxId,
    this.locateInTreeOnly = false,
  });

  final int taxId;
  final bool locateInTreeOnly;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is ScannerSelection &&
            taxId == other.taxId &&
            locateInTreeOnly == other.locateInTreeOnly;
  }

  @override
  int get hashCode => Object.hash(taxId, locateInTreeOnly);
}
