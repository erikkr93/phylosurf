import '../data/taxon_filter.dart';

/// Export file format.
enum CladogramExportFormat {
  pdf,
  svg,
}

/// Horizontal text anchor relative to `(label.x, label.y)`.
enum CladogramTextAnchor {
  start,
  center,
  end,
}

/// Cladogram geometric arrangement.
enum CladogramLayoutType {
  conventional,
  circular,
}

/// Branch connector geometry.
enum CladogramBranchStyle {
  orthogonal,
  curved,
  slanted,
}

/// Standard PDF page sizes plus dynamic auto-sizing.
enum CladogramPagePreset {
  autoFit,
  a4,
  a3,
  a2,
  a1,
  a0,
  letter,
  tabloid,
}

/// Orientation for fixed paper presets.
enum CladogramPageOrientation {
  portrait,
  landscape,
}

/// Label & row spacing density preset.
enum CladogramDensity {
  compact,
  balanced,
  spacious,
}

/// Color palette for branches, nodes, and text.
enum CladogramColorScheme {
  monochrome,
  phyloSurfTeal,
  cladeColors,
}

/// Controls which internal (non-leaf) nodes receive labels.
enum InternalLabelMode {
  none,
  majorRanks,
  all,
}

/// Major taxonomic ranks displayed prominently in rank pickers and internal
/// node labeling.
const Set<String> kMajorTaxonomicRanks = {
  'domain',
  'superkingdom',
  'realm',
  'kingdom',
  'phylum',
  'class',
  'order',
  'family',
  'genus',
  'species',
};

/// Ordered list of selectable target ranks from top to bottom.
const List<String> kSelectableTargetRanks = [
  'domain',
  'kingdom',
  'subkingdom',
  'phylum',
  'subphylum',
  'superclass',
  'class',
  'subclass',
  'infraclass',
  'superorder',
  'order',
  'suborder',
  'infraorder',
  'superfamily',
  'family',
  'subfamily',
  'tribe',
  'genus',
  'subgenus',
  'species group',
  'species',
  'subspecies',
  'varietas',
  'strain',
];

/// Returns the base portrait dimensions `(widthPt, heightPt)` in PDF points
/// (1 inch = 72 pt) for fixed presets, or `null` for [CladogramPagePreset.autoFit].
(double widthPt, double heightPt)? pagePresetPortraitSizePt(
  CladogramPagePreset preset,
) {
  return switch (preset) {
    CladogramPagePreset.autoFit => null,
    CladogramPagePreset.a4 => (595.28, 841.89),
    CladogramPagePreset.a3 => (841.89, 1190.55),
    CladogramPagePreset.a2 => (1190.55, 1683.78),
    CladogramPagePreset.a1 => (1683.78, 2383.94),
    CladogramPagePreset.a0 => (2383.94, 3370.39),
    CladogramPagePreset.letter => (612.0, 792.0),
    CladogramPagePreset.tabloid => (792.0, 1224.0),
  };
}

/// Returns human-readable display label for a [CladogramPagePreset].
String pagePresetLabel(CladogramPagePreset preset) {
  return switch (preset) {
    CladogramPagePreset.autoFit => 'Auto-fit canvas',
    CladogramPagePreset.a4 => 'A4 (210 × 297 mm)',
    CladogramPagePreset.a3 => 'A3 (297 × 420 mm)',
    CladogramPagePreset.a2 => 'A2 (420 × 594 mm)',
    CladogramPagePreset.a1 => 'A1 (594 × 841 mm)',
    CladogramPagePreset.a0 => 'A0 (841 × 1189 mm)',
    CladogramPagePreset.letter => 'US Letter (8.5 × 11 in)',
    CladogramPagePreset.tabloid => 'Tabloid (11 × 17 in)',
  };
}

/// Returns a display-friendly title-cased rank name.
String formatRankDisplayName(String rank) {
  final trimmed = rank.trim();
  if (trimmed.isEmpty) return 'No rank';
  return trimmed
      .split(' ')
      .map(
        (word) => word.isEmpty
            ? ''
            : '${word[0].toUpperCase()}${word.substring(1).toLowerCase()}',
      )
      .join(' ');
}

/// Returns whether a taxon at [rank] should be italicized under standard
/// biological nomenclature (genus level and below).
bool shouldItalicizeRank(String rank) {
  final order = taxonomicRankOrder(rank);
  if (order == null) return false;
  final genusOrder = taxonomicRankOrder('genus')!;
  return order >= genusOrder;
}

/// Returns selectable target ranks strictly below [rootRankOrder].
/// If [hideSubspecies] is true, infraspecific ranks below `species` are omitted.
List<String> availableTargetRanksBelow({
  required int rootRankOrder,
  required bool hideSubspecies,
}) {
  final speciesOrder = taxonomicRankOrder('species')!;
  final out = <String>[];
  for (final rank in kSelectableTargetRanks) {
    final order = taxonomicRankOrder(rank);
    if (order == null) continue;
    if (order <= rootRankOrder) continue;
    if (hideSubspecies && order > speciesOrder) continue;
    out.add(rank);
  }
  return out;
}

/// Chooses a sensible default target rank ~2 major steps below [rootRankOrder]
/// so opening the dialog produces an immediately readable preview.
String defaultTargetRankForRoot({
  required int rootRankOrder,
  required bool hideSubspecies,
}) {
  final candidates = availableTargetRanksBelow(
    rootRankOrder: rootRankOrder,
    hideSubspecies: hideSubspecies,
  );
  if (candidates.isEmpty) {
    return hideSubspecies ? 'species' : 'subspecies';
  }

  final preferred = switch (rootRankOrder) {
    < 20 => 'phylum',
    < 40 => 'phylum',
    < 70 => 'class',
    < 110 => 'order',
    < 170 => 'family',
    < 220 => 'family',
    < 260 => 'genus',
    < 340 => 'species',
    _ => candidates.first,
  };

  if (candidates.contains(preferred)) {
    return preferred;
  }
  // Pick the first major rank available, or fall back to the first candidate.
  for (final rank in candidates) {
    if (kMajorTaxonomicRanks.contains(rank)) {
      return rank;
    }
  }
  return candidates.first;
}

/// Complete configuration for cladogram extraction, layout, and PDF export.
class CladogramExportConfig {
  const CladogramExportConfig({
    required this.rootTaxId,
    required this.targetRank,
    this.hideNonSpecific = true,
    this.hideSubspecies = true,
    this.collapseMonotypicUnranked = true,
    this.ladderize = false,
    this.maxTips = 3000,
    this.layoutType = CladogramLayoutType.conventional,
    this.branchStyle = CladogramBranchStyle.orthogonal,
    this.alignTips = true,
    this.circularOpenAngleDeg = 0.0,
    this.pagePreset = CladogramPagePreset.autoFit,
    this.orientation = CladogramPageOrientation.landscape,
    this.density = CladogramDensity.balanced,
    this.fontSizeScale = 1.0,
    this.lineWidthPt = 0.9,
    this.colorScheme = CladogramColorScheme.phyloSurfTeal,
    this.internalLabelMode = InternalLabelMode.majorRanks,
    this.showRankTags = false,
    this.showCommonNames = false,
    this.showTaxIds = false,
    this.italicizeScientificNames = true,
    this.highlightPolytypicClades = true,
    this.softenRepeatedGenus = true,
    this.abbreviateRepeatedGenus = false,
    this.showHeaderAndFooter = true,
    this.databaseDateLabel,
  });

  factory CladogramExportConfig.fromMap(Map<String, Object?> map) {
    return CladogramExportConfig(
      rootTaxId: map['rootTaxId'] as int,
      targetRank: map['targetRank'] as String,
      hideNonSpecific: map['hideNonSpecific'] as bool? ?? true,
      hideSubspecies: map['hideSubspecies'] as bool? ?? true,
      collapseMonotypicUnranked:
          map['collapseMonotypicUnranked'] as bool? ?? true,
      ladderize: map['ladderize'] as bool? ?? false,
      maxTips: map['maxTips'] as int? ?? 3000,
      layoutType: CladogramLayoutType.values[map['layoutType'] as int? ?? 0],
      branchStyle: CladogramBranchStyle.values[map['branchStyle'] as int? ?? 0],
      alignTips: map['alignTips'] as bool? ?? true,
      circularOpenAngleDeg:
          (map['circularOpenAngleDeg'] as num?)?.toDouble() ?? 0.0,
      pagePreset: CladogramPagePreset.values[map['pagePreset'] as int? ?? 0],
      orientation:
          CladogramPageOrientation.values[map['orientation'] as int? ?? 1],
      density: CladogramDensity.values[map['density'] as int? ?? 1],
      fontSizeScale: (map['fontSizeScale'] as num?)?.toDouble() ?? 1.0,
      lineWidthPt: (map['lineWidthPt'] as num?)?.toDouble() ?? 0.9,
      colorScheme: CladogramColorScheme.values[map['colorScheme'] as int? ?? 1],
      internalLabelMode:
          InternalLabelMode.values[map['internalLabelMode'] as int? ?? 1],
      showRankTags: map['showRankTags'] as bool? ?? false,
      showCommonNames: map['showCommonNames'] as bool? ?? false,
      showTaxIds: map['showTaxIds'] as bool? ?? false,
      italicizeScientificNames:
          map['italicizeScientificNames'] as bool? ?? true,
      highlightPolytypicClades:
          map['highlightPolytypicClades'] as bool? ?? true,
      softenRepeatedGenus: map['softenRepeatedGenus'] as bool? ?? true,
      abbreviateRepeatedGenus:
          map['abbreviateRepeatedGenus'] as bool? ?? false,
      showHeaderAndFooter: map['showHeaderAndFooter'] as bool? ?? true,
      databaseDateLabel: map['databaseDateLabel'] as String?,
    );
  }

  final int rootTaxId;
  final String targetRank;
  final bool hideNonSpecific;
  final bool hideSubspecies;
  final bool collapseMonotypicUnranked;
  final bool ladderize;
  final int maxTips;
  final CladogramLayoutType layoutType;
  final CladogramBranchStyle branchStyle;
  final bool alignTips;
  final double circularOpenAngleDeg;
  final CladogramPagePreset pagePreset;
  final CladogramPageOrientation orientation;
  final CladogramDensity density;
  final double fontSizeScale;
  final double lineWidthPt;
  final CladogramColorScheme colorScheme;
  final InternalLabelMode internalLabelMode;
  final bool showRankTags;
  final bool showCommonNames;
  final bool showTaxIds;
  final bool italicizeScientificNames;
  final bool highlightPolytypicClades;
  final bool softenRepeatedGenus;
  final bool abbreviateRepeatedGenus;
  final bool showHeaderAndFooter;
  final String? databaseDateLabel;

  /// Cache key for Stage 1 (SQLite subtree extraction). Changing visual-only
  /// fields does not invalidate the cached extracted subtree.
  String get extractionCacheKey =>
      '$rootTaxId|${targetRank.trim().toLowerCase()}|$hideNonSpecific|$hideSubspecies|'
      '$collapseMonotypicUnranked|$ladderize|$maxTips|$showCommonNames';

  CladogramExportConfig copyWith({
    int? rootTaxId,
    String? targetRank,
    bool? hideNonSpecific,
    bool? hideSubspecies,
    bool? collapseMonotypicUnranked,
    bool? ladderize,
    int? maxTips,
    CladogramLayoutType? layoutType,
    CladogramBranchStyle? branchStyle,
    bool? alignTips,
    double? circularOpenAngleDeg,
    CladogramPagePreset? pagePreset,
    CladogramPageOrientation? orientation,
    CladogramDensity? density,
    double? fontSizeScale,
    double? lineWidthPt,
    CladogramColorScheme? colorScheme,
    InternalLabelMode? internalLabelMode,
    bool? showRankTags,
    bool? showCommonNames,
    bool? showTaxIds,
    bool? italicizeScientificNames,
    bool? highlightPolytypicClades,
    bool? softenRepeatedGenus,
    bool? abbreviateRepeatedGenus,
    bool? showHeaderAndFooter,
    String? databaseDateLabel,
  }) {
    return CladogramExportConfig(
      rootTaxId: rootTaxId ?? this.rootTaxId,
      targetRank: targetRank ?? this.targetRank,
      hideNonSpecific: hideNonSpecific ?? this.hideNonSpecific,
      hideSubspecies: hideSubspecies ?? this.hideSubspecies,
      collapseMonotypicUnranked:
          collapseMonotypicUnranked ?? this.collapseMonotypicUnranked,
      ladderize: ladderize ?? this.ladderize,
      maxTips: maxTips ?? this.maxTips,
      layoutType: layoutType ?? this.layoutType,
      branchStyle: branchStyle ?? this.branchStyle,
      alignTips: alignTips ?? this.alignTips,
      circularOpenAngleDeg: circularOpenAngleDeg ?? this.circularOpenAngleDeg,
      pagePreset: pagePreset ?? this.pagePreset,
      orientation: orientation ?? this.orientation,
      density: density ?? this.density,
      fontSizeScale: fontSizeScale ?? this.fontSizeScale,
      lineWidthPt: lineWidthPt ?? this.lineWidthPt,
      colorScheme: colorScheme ?? this.colorScheme,
      internalLabelMode: internalLabelMode ?? this.internalLabelMode,
      showRankTags: showRankTags ?? this.showRankTags,
      showCommonNames: showCommonNames ?? this.showCommonNames,
      showTaxIds: showTaxIds ?? this.showTaxIds,
      italicizeScientificNames:
          italicizeScientificNames ?? this.italicizeScientificNames,
      highlightPolytypicClades:
          highlightPolytypicClades ?? this.highlightPolytypicClades,
      softenRepeatedGenus: softenRepeatedGenus ?? this.softenRepeatedGenus,
      abbreviateRepeatedGenus:
          abbreviateRepeatedGenus ?? this.abbreviateRepeatedGenus,
      showHeaderAndFooter: showHeaderAndFooter ?? this.showHeaderAndFooter,
      databaseDateLabel: databaseDateLabel ?? this.databaseDateLabel,
    );
  }

  Map<String, Object?> toMap() => {
    'rootTaxId': rootTaxId,
    'targetRank': targetRank,
    'hideNonSpecific': hideNonSpecific,
    'hideSubspecies': hideSubspecies,
    'collapseMonotypicUnranked': collapseMonotypicUnranked,
    'ladderize': ladderize,
    'maxTips': maxTips,
    'layoutType': layoutType.index,
    'branchStyle': branchStyle.index,
    'alignTips': alignTips,
    'circularOpenAngleDeg': circularOpenAngleDeg,
    'pagePreset': pagePreset.index,
    'orientation': orientation.index,
    'density': density.index,
    'fontSizeScale': fontSizeScale,
    'lineWidthPt': lineWidthPt,
    'colorScheme': colorScheme.index,
    'internalLabelMode': internalLabelMode.index,
    'showRankTags': showRankTags,
    'showCommonNames': showCommonNames,
    'showTaxIds': showTaxIds,
    'italicizeScientificNames': italicizeScientificNames,
    'highlightPolytypicClades': highlightPolytypicClades,
    'softenRepeatedGenus': softenRepeatedGenus,
    'abbreviateRepeatedGenus': abbreviateRepeatedGenus,
    'showHeaderAndFooter': showHeaderAndFooter,
    'databaseDateLabel': databaseDateLabel,
  };
}

/// Extracted subtree node used by the layout engine.
class CladogramTreeNode {
  CladogramTreeNode({
    required this.taxId,
    required this.scientificName,
    required this.rank,
    this.commonName,
    List<CladogramTreeNode>? children,
    this.depth = 0,
    this.maxSubtreeDepth = 0,
    this.tipCount = 1,
    this.cladeColorIndex = -1,
    this.endedAboveTarget = false,
  }) : children = children ?? <CladogramTreeNode>[];

  final int taxId;
  final String scientificName;
  final String rank;
  String? commonName;
  List<CladogramTreeNode> children;
  int depth;
  int maxSubtreeDepth;
  int tipCount;
  int cladeColorIndex;

  /// True when this leaf stopped above the target rank because its children
  /// skipped past the target rank.
  bool endedAboveTarget;

  bool get isLeaf => children.isEmpty;
}

/// Output of Stage 1 (SQLite subtree extraction).
class CladogramExtractionResult {
  const CladogramExtractionResult({
    required this.root,
    required this.totalNodes,
    required this.tipCount,
    required this.maxDepth,
    required this.truncatedByCap,
    required this.skippedRankLeafCount,
  });

  final CladogramTreeNode root;
  final int totalNodes;
  final int tipCount;
  final int maxDepth;
  final bool truncatedByCap;
  final int skippedRankLeafCount;
}

enum CladogramSegmentKind {
  line,
  cubicBezier,
  arc,
}

/// A single vector stroke primitive in Y-down PDF point coordinates.
class CladogramPathSegment {
  const CladogramPathSegment.line({
    required this.x1,
    required this.y1,
    required this.x2,
    required this.y2,
    required this.colorArgb,
    required this.strokeWidth,
    this.dashed = false,
  })  : kind = CladogramSegmentKind.line,
        cx1 = 0,
        cy1 = 0,
        cx2 = 0,
        cy2 = 0;

  const CladogramPathSegment.cubicBezier({
    required this.x1,
    required this.y1,
    required this.cx1,
    required this.cy1,
    required this.cx2,
    required this.cy2,
    required this.x2,
    required this.y2,
    required this.colorArgb,
    required this.strokeWidth,
    this.dashed = false,
  }) : kind = CladogramSegmentKind.cubicBezier;

  /// Circular arc centered at `(x1, y1)` with radius `cx1`, starting at
  /// `cy1` radians (0 = +X, positive = clockwise in Y-down coordinates),
  /// sweeping by `cx2` radians.
  const CladogramPathSegment.arc({
    required double centerX,
    required double centerY,
    required double radius,
    required double startAngleRad,
    required double sweepAngleRad,
    required this.colorArgb,
    required this.strokeWidth,
    this.dashed = false,
  })  : kind = CladogramSegmentKind.arc,
        x1 = centerX,
        y1 = centerY,
        cx1 = radius,
        cy1 = startAngleRad,
        cx2 = sweepAngleRad,
        cy2 = 0,
        x2 = 0,
        y2 = 0;

  final CladogramSegmentKind kind;
  final double x1;
  final double y1;
  final double cx1;
  final double cy1;
  final double cx2;
  final double cy2;
  final double x2;
  final double y2;
  final int colorArgb;
  final double strokeWidth;
  final bool dashed;

  double get centerX => x1;
  double get centerY => y1;
  double get radius => cx1;
  double get startAngleRad => cy1;
  double get sweepAngleRad => cx2;

  bool get isChainable =>
      kind == CladogramSegmentKind.line ||
      kind == CladogramSegmentKind.cubicBezier;
  double get startX => x1;
  double get startY => y1;
  double get endX => x2;
  double get endY => y2;
}

/// A filled circular node marker in Y-down PDF point coordinates.
class CladogramNodeDot {
  const CladogramNodeDot({
    required this.x,
    required this.y,
    required this.radius,
    required this.colorArgb,
    required this.isLeaf,
  });

  final double x;
  final double y;
  final double radius;
  final int colorArgb;
  final bool isLeaf;
}

/// Subtle annular background wedge and optional outer clade arc strip for
/// grouping polytypic clades in circular cladograms.
class CladogramSectorWedge {
  const CladogramSectorWedge({
    required this.centerX,
    required this.centerY,
    required this.innerRadius,
    required this.outerRadius,
    required this.startAngleRad,
    required this.sweepAngleRad,
    required this.fillColorArgb,
    this.outerArcColorArgb,
    this.outerArcRadius,
    this.outerArcWidth = 1.6,
  });

  final double centerX;
  final double centerY;
  final double innerRadius;
  final double outerRadius;
  final double startAngleRad;
  final double sweepAngleRad;
  final int fillColorArgb;
  final int? outerArcColorArgb;
  final double? outerArcRadius;
  final double outerArcWidth;
}

/// A styled text run inside a [CladogramLabel], enabling biological
/// nomenclature styling (italic Latin epithets + upright Roman qualifiers,
/// soft-slate repeated genus + dark-charcoal species epithet).
class CladogramTextSpan {
  const CladogramTextSpan({
    required this.text,
    required this.colorArgb,
    this.italic = false,
    this.bold = false,
    this.fontSizeScale = 1.0,
  });

  final String text;
  final int colorArgb;
  final bool italic;
  final bool bold;
  final double fontSizeScale;
}

/// A text label anchored at `(x, y)` in Y-down PDF point coordinates.
class CladogramLabel {
  const CladogramLabel({
    required this.text,
    this.secondaryText,
    this.spans = const <CladogramTextSpan>[],
    required this.x,
    required this.y,
    required this.fontSize,
    required this.colorArgb,
    this.secondaryColorArgb = 0xFF64748B,
    this.angleRad = 0.0,
    this.textAnchor = CladogramTextAnchor.start,
    this.italic = false,
    this.bold = false,
    this.isLeaf = true,
    this.priority = 1,
    this.haloColorArgb,
    this.haloWidthPt = 0.0,
  });

  final String text;
  final String? secondaryText;
  final List<CladogramTextSpan> spans;
  final double x;
  final double y;
  final double fontSize;
  final int colorArgb;
  final int secondaryColorArgb;
  final double angleRad;
  final CladogramTextAnchor textAnchor;
  final bool italic;
  final bool bold;
  final bool isLeaf;

  /// Lower values are higher priority for preview LOD when zoomed out.
  final int priority;

  /// Optional crisp halo outline behind text (e.g. white `#FFFFFFFF`) so
  /// branch strokes never strike through internal clade annotations.
  final int? haloColorArgb;
  final double haloWidthPt;

  bool get alignRight => textAnchor == CladogramTextAnchor.end;
  bool get alignCenter => textAnchor == CladogramTextAnchor.center;

  /// Returns explicit [spans] if populated, otherwise synthesizes spans from
  /// legacy [text] + [secondaryText].
  List<CladogramTextSpan> get resolvedSpans {
    if (spans.isNotEmpty) return spans;
    return [
      CladogramTextSpan(
        text: text,
        colorArgb: colorArgb,
        italic: italic,
        bold: bold,
      ),
      if (secondaryText != null && secondaryText!.isNotEmpty)
        CladogramTextSpan(
          text: secondaryText!,
          colorArgb: secondaryColorArgb,
          italic: false,
          bold: false,
          fontSizeScale: 0.92,
        ),
    ];
  }
}

/// Summary statistics for the computed cladogram scene.
class CladogramSceneStats {
  const CladogramSceneStats({
    required this.rootName,
    required this.rootRank,
    required this.targetRank,
    required this.tipCount,
    required this.totalNodes,
    required this.maxDepth,
    required this.truncatedByCap,
    required this.skippedRankLeafCount,
    required this.widthPt,
    required this.heightPt,
    required this.effectiveFontSizePt,
    required this.isCrowded,
    required this.clampedToMaxPageSize,
  });

  final String rootName;
  final String rootRank;
  final String targetRank;
  final int tipCount;
  final int totalNodes;
  final int maxDepth;
  final bool truncatedByCap;
  final int skippedRankLeafCount;
  final double widthPt;
  final double heightPt;
  final double effectiveFontSizePt;
  final bool isCrowded;
  final bool clampedToMaxPageSize;

  double get widthMm => widthPt * 25.4 / 72.0;
  double get heightMm => heightPt * 25.4 / 72.0;
}

/// Complete vector scene shared identically between live preview, PDF, and SVG export.
class CladogramScene {
  const CladogramScene({
    required this.widthPt,
    required this.heightPt,
    required this.backgroundColorArgb,
    required this.dividerColorArgb,
    required this.headerRuleY,
    required this.footerRuleY,
    required this.marginPt,
    this.sectorWedges = const <CladogramSectorWedge>[],
    required this.segments,
    required this.dots,
    required this.labels,
    required this.titleText,
    required this.subtitleText,
    required this.footerLeftText,
    required this.footerRightText,
    required this.showHeaderAndFooter,
    required this.stats,
  });

  final double widthPt;
  final double heightPt;
  final int backgroundColorArgb;
  final int dividerColorArgb;
  final double headerRuleY;
  final double footerRuleY;
  final double marginPt;
  final List<CladogramSectorWedge> sectorWedges;
  final List<CladogramPathSegment> segments;
  final List<CladogramNodeDot> dots;
  final List<CladogramLabel> labels;
  final String titleText;
  final String subtitleText;
  final String footerLeftText;
  final String footerRightText;
  final bool showHeaderAndFooter;
  final CladogramSceneStats stats;

  ({double titlePt, double subtitlePt, double footerPt})
      get fittedHeaderFooterFonts {
    final baseTitle = (widthPt * 0.017).clamp(11.0, 18.0);
    final baseSubtitle = (baseTitle * 0.65).clamp(7.5, 11.0);
    final footerPt = (baseTitle * 0.60).clamp(7.0, 10.0);
    final availW = (widthPt - marginPt * 2.0).clamp(80.0, 14000.0);
    final estTitleW = titleText.length * baseTitle * 0.60;
    final titlePt = estTitleW > availW
        ? (baseTitle * (availW / estTitleW)).clamp(7.0, baseTitle)
        : baseTitle;
    final estSubW = subtitleText.length * baseSubtitle * 0.56;
    final subtitlePt = estSubW > availW
        ? (baseSubtitle * (availW / estSubW)).clamp(6.0, baseSubtitle)
        : baseSubtitle;
    return (
      titlePt: titlePt,
      subtitlePt: subtitlePt,
      footerPt: footerPt,
    );
  }
}
