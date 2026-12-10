import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:vector_math/vector_math_64.dart';

import 'cladogram_models.dart';

/// In-memory TrueType font bytes for the 4 font styles used by [CladogramPdfRenderer].
///
/// Must contain static (non-variable) TrueType fonts without an OpenType `fvar`
/// table, since `package:pdf`'s TTF loader does not support variable fonts.
class CladogramFontBundle {
  const CladogramFontBundle({
    required this.regular,
    required this.italic,
    required this.bold,
    required this.boldItalic,
  });

  final Uint8List regular;
  final Uint8List italic;
  final Uint8List bold;
  final Uint8List boldItalic;
}

/// Renders a [CladogramScene] into a true-vector PDF document using `package:pdf`.
///
/// Supports annular clade background wedges, exact cubic-Bezier circular arcs,
/// multi-span biological nomenclature typography, optical radial centering, and
/// vector stroke halo outlines (`PdfTextRenderingMode.stroke` + `fill`).
///
/// Runs cleanly in a background Dart [Isolate] with zero Flutter UI dependency.
class CladogramPdfRenderer {
  const CladogramPdfRenderer._();

  /// Returns `true` if [bytes] begins with an OpenType sfnt table directory
  /// containing an `'fvar'` (variable font) table.
  static bool hasOpenTypeFvarTable(Uint8List bytes) {
    if (bytes.length < 12) return false;
    final numTables = (bytes[4] << 8) | bytes[5];
    if (12 + numTables * 16 > bytes.length) return false;
    for (var i = 0; i < numTables; i++) {
      final offset = 12 + i * 16;
      if (bytes[offset] == 0x66 &&
          bytes[offset + 1] == 0x76 &&
          bytes[offset + 2] == 0x61 &&
          bytes[offset + 3] == 0x72) {
        return true;
      }
    }
    return false;
  }

  static Future<Uint8List> renderToBytes(
    CladogramScene scene, {
    bool allowSystemFonts = true,
    bool compress = true,
    CladogramFontBundle? bundledFonts,
  }) async {
    final doc = PdfDocument(
      compress: compress,
      version: PdfVersion.pdf_1_5,
    );

    var needsItalic = false;
    var needsBold = scene.showHeaderAndFooter;
    var needsBoldItalic = false;
    for (final label in scene.labels) {
      for (final span in label.resolvedSpans) {
        if (span.bold && span.italic) {
          needsBoldItalic = true;
        } else if (span.italic) {
          needsItalic = true;
        } else if (span.bold) {
          needsBold = true;
        }
      }
    }

    final fonts = _loadFonts(
      doc,
      allowSystemFonts: allowSystemFonts,
      needsItalic: needsItalic,
      needsBold: needsBold,
      needsBoldItalic: needsBoldItalic,
      bundledFonts: bundledFonts,
    );
    const maxPdfMediaBoxPt = 14000.0;
    final maxSceneDim = math.max(scene.widthPt, scene.heightPt);
    final pdfScale =
        maxSceneDim > maxPdfMediaBoxPt ? (maxPdfMediaBoxPt / maxSceneDim) : 1.0;

    final page = PdfPage(
      doc,
      pageFormat: PdfPageFormat(
        scene.widthPt * pdfScale,
        scene.heightPt * pdfScale,
      ),
    );
    final g = page.getGraphics();
    if (pdfScale < 1.0) {
      g.setTransform(Matrix4.diagonal3Values(pdfScale, pdfScale, 1.0));
    }
    final h = scene.heightPt;

    // 1. Page background
    g
      ..setFillColor(_pdfColor(scene.backgroundColorArgb))
      ..drawRect(0, 0, scene.widthPt, scene.heightPt)
      ..fillPath();

    // 2. Subtle polytypic clade background sector wedges & outer clade arc strips
    for (final wedge in scene.sectorWedges) {
      _drawSectorWedge(g, wedge, h);
    }

    // 3. Header and footer chrome
    if (scene.showHeaderAndFooter) {
      _drawHeaderAndFooter(g, scene, fonts, h);
    }

    // 4. Vector branch segments (lines, cubic Beziers, exact circular arcs)
    g
      ..setLineCap(PdfLineCap.round)
      ..setLineJoin(PdfLineJoin.round);

    int? activeColor;
    double? activeWidth;
    var activeDashed = false;

    void ensureStrokeState(CladogramPathSegment seg) {
      if (activeColor != seg.colorArgb) {
        g.setStrokeColor(_pdfColor(seg.colorArgb));
        activeColor = seg.colorArgb;
      }
      if (activeWidth == null || (activeWidth! - seg.strokeWidth).abs() >= 1e-4) {
        g.setLineWidth(seg.strokeWidth);
        activeWidth = seg.strokeWidth;
      }
      if (activeDashed != seg.dashed) {
        if (seg.dashed) {
          g.setLineDashPattern(<double>[2.0, 2.0]);
        } else {
          g.setLineDashPattern();
        }
        activeDashed = seg.dashed;
      }
    }

    var segIdx = 0;
    while (segIdx < scene.segments.length) {
      final seg = scene.segments[segIdx];
      if (!seg.isChainable) {
        if (seg.sweepAngleRad.abs() >= 1e-6 && seg.radius > 0) {
          ensureStrokeState(seg);
          _strokeArc(
            g,
            cx: seg.centerX,
            cy: seg.centerY,
            radius: seg.radius,
            startAngle: seg.startAngleRad,
            sweepAngle: seg.sweepAngleRad,
            h: h,
          );
        }
        segIdx++;
        continue;
      }

      ensureStrokeState(seg);
      g.moveTo(seg.startX, h - seg.startY);
      var curX = seg.endX;
      var curY = seg.endY;
      var endIdx = segIdx;
      while (endIdx < scene.segments.length) {
        final s = scene.segments[endIdx];
        if (endIdx > segIdx) {
          if (!s.isChainable ||
              s.colorArgb != seg.colorArgb ||
              (s.strokeWidth - seg.strokeWidth).abs() >= 1e-4 ||
              s.dashed != seg.dashed ||
              (s.startX - curX).abs() >= 1e-2 ||
              (s.startY - curY).abs() >= 1e-2) {
            break;
          }
        }
        if (s.kind == CladogramSegmentKind.line) {
          g.lineTo(s.x2, h - s.y2);
        } else {
          g.curveTo(
            s.cx1,
            h - s.cy1,
            s.cx2,
            h - s.cy2,
            s.x2,
            h - s.y2,
          );
        }
        curX = s.endX;
        curY = s.endY;
        endIdx++;
      }
      g.strokePath();
      segIdx = endIdx;
    }

    if (activeDashed) {
      g.setLineDashPattern();
    }

    // 5. Node dots
    for (final dot in scene.dots) {
      if (dot.radius <= 0) continue;
      g
        ..setFillColor(_pdfColor(dot.colorArgb))
        ..drawEllipse(dot.x, h - dot.y, dot.radius, dot.radius)
        ..fillPath();
    }

    // 6. Vector text labels (multi-span with optional white halo outlines)
    for (final label in scene.labels) {
      _drawLabel(g, label, fonts, h);
    }

    return doc.save();
  }

  static void _drawSectorWedge(
    PdfGraphics g,
    CladogramSectorWedge wedge,
    double h,
  ) {
    final sweep = wedge.sweepAngleRad;
    if (sweep.abs() < 1e-5 || wedge.outerRadius <= wedge.innerRadius) {
      return;
    }

    final cx = wedge.centerX;
    final cy = wedge.centerY;
    final rIn = wedge.innerRadius;
    final rOut = wedge.outerRadius;
    final aStart = wedge.startAngleRad;
    final aEnd = aStart + sweep;

    // Fill annular sector wedge: outer arc forward -> line -> inner arc backward.
    g.setFillColor(_pdfColor(wedge.fillColorArgb));
    _appendArcPath(
      g,
      cx: cx,
      cy: cy,
      radius: rOut,
      startAngle: aStart,
      sweepAngle: sweep,
      h: h,
      moveToStart: true,
    );
    if (rIn > 0.2) {
      final innerEndX = cx + rIn * math.cos(aEnd);
      final innerEndY = cy + rIn * math.sin(aEnd);
      g.lineTo(innerEndX, h - innerEndY);
      _appendArcPath(
        g,
        cx: cx,
        cy: cy,
        radius: rIn,
        startAngle: aEnd,
        sweepAngle: -sweep,
        h: h,
        moveToStart: false,
      );
    } else {
      g.lineTo(cx, h - cy);
    }
    g
      ..closePath()
      ..fillPath();

    // Optional thin colored clade arc strip positioned just inside tip labels.
    if (wedge.outerArcColorArgb != null &&
        wedge.outerArcRadius != null &&
        wedge.outerArcWidth > 0) {
      g
        ..setStrokeColor(_pdfColor(wedge.outerArcColorArgb!))
        ..setLineWidth(wedge.outerArcWidth)
        ..setLineCap(PdfLineCap.round);
      _strokeArc(
        g,
        cx: cx,
        cy: cy,
        radius: wedge.outerArcRadius!,
        startAngle: aStart,
        sweepAngle: sweep,
        h: h,
      );
    }
  }

  static void _drawHeaderAndFooter(
    PdfGraphics g,
    CladogramScene scene,
    _PdfFontSet fonts,
    double h,
  ) {
    final margin = scene.marginPt;
    final hf = scene.fittedHeaderFooterFonts;
    final titleFontSize = hf.titlePt;
    final subtitleFontSize = hf.subtitlePt;
    final footerFontSize = hf.footerPt;

    final titleY = h - (margin + titleFontSize * 0.95);
    final subtitleY = h - (margin + titleFontSize * 1.95);

    g
      ..setFillColor(_pdfColor(0xFF0F172A))
      ..drawString(
        fonts.bold,
        titleFontSize,
        fonts.sanitize(scene.titleText),
        margin,
        titleY,
      )
      ..setFillColor(_pdfColor(0xFF475569))
      ..drawString(
        fonts.regular,
        subtitleFontSize,
        fonts.sanitize(scene.subtitleText),
        margin,
        subtitleY,
      );

    final headerRulePdfY = h - scene.headerRuleY;
    g
      ..setStrokeColor(_pdfColor(scene.dividerColorArgb))
      ..setLineWidth(0.6)
      ..moveTo(margin, headerRulePdfY)
      ..lineTo(scene.widthPt - margin, headerRulePdfY)
      ..strokePath();

    final footerRulePdfY = h - scene.footerRuleY;
    g
      ..setStrokeColor(_pdfColor(scene.dividerColorArgb))
      ..setLineWidth(0.5)
      ..moveTo(margin, footerRulePdfY)
      ..lineTo(scene.widthPt - margin, footerRulePdfY)
      ..strokePath();

    final footerTextY = footerRulePdfY - footerFontSize * 1.25;
    final leftStr = fonts.sanitize(scene.footerLeftText);
    final rightStr = fonts.sanitize(scene.footerRightText);
    final rightWidth =
        fonts.regular.stringMetrics(rightStr).width * footerFontSize;

    g
      ..setFillColor(_pdfColor(0xFF64748B))
      ..drawString(fonts.regular, footerFontSize, leftStr, margin, footerTextY)
      ..drawString(
        fonts.regular,
        footerFontSize,
        rightStr,
        math.max(margin, scene.widthPt - margin - rightWidth),
        footerTextY,
      );
  }

  static void _strokeArc(
    PdfGraphics g, {
    required double cx,
    required double cy,
    required double radius,
    required double startAngle,
    required double sweepAngle,
    required double h,
  }) {
    if (sweepAngle.abs() < 1e-6 || radius <= 0) return;
    _appendArcPath(
      g,
      cx: cx,
      cy: cy,
      radius: radius,
      startAngle: startAngle,
      sweepAngle: sweepAngle,
      h: h,
      moveToStart: true,
    );
    g.strokePath();
  }

  /// Subdivides a circular arc into exact cubic Bezier chunks (`<= pi/4` rad
  /// each) for artifact-free vector curves in PDF.
  static void _appendArcPath(
    PdfGraphics g, {
    required double cx,
    required double cy,
    required double radius,
    required double startAngle,
    required double sweepAngle,
    required double h,
    required bool moveToStart,
  }) {
    final steps = math.max(1, (sweepAngle.abs() / (math.pi * 0.25)).ceil());
    final stepAngle = sweepAngle / steps;

    var a0 = startAngle;
    var p0x = cx + radius * math.cos(a0);
    var p0y = cy + radius * math.sin(a0);
    if (moveToStart) {
      g.moveTo(p0x, h - p0y);
    }

    for (var i = 0; i < steps; i++) {
      final a1 = a0 + stepAngle;
      final da = a1 - a0;
      final k = (4.0 / 3.0) * math.tan(da * 0.25);

      final c1x = p0x - k * radius * math.sin(a0);
      final c1y = p0y + k * radius * math.cos(a0);

      final p1x = cx + radius * math.cos(a1);
      final p1y = cy + radius * math.sin(a1);

      final c2x = p1x + k * radius * math.sin(a1);
      final c2y = p1y - k * radius * math.cos(a1);

      g.curveTo(c1x, h - c1y, c2x, h - c2y, p1x, h - p1y);

      a0 = a1;
      p0x = p1x;
      p0y = p1y;
    }
  }

  static void _drawLabel(
    PdfGraphics g,
    CladogramLabel label,
    _PdfFontSet fonts,
    double h,
  ) {
    final spans = label.resolvedSpans;
    if (spans.isEmpty) return;

    final prepared = <({
      PdfFont font,
      double fontSize,
      String text,
      double width,
      int colorArgb,
    })>[];

    var totalWidth = 0.0;
    for (final span in spans) {
      if (span.text.isEmpty) continue;
      final font = fonts.select(bold: span.bold, italic: span.italic);
      final fs = label.fontSize * span.fontSizeScale;
      final text = fonts.sanitize(span.text);
      final width = font.stringMetrics(text).width * fs;
      prepared.add((
        font: font,
        fontSize: fs,
        text: text,
        width: width,
        colorArgb: span.colorArgb,
      ));
      totalWidth += width;
    }
    if (prepared.isEmpty) return;

    final double startX = switch (label.textAnchor) {
      CladogramTextAnchor.start => 0.0,
      CladogramTextAnchor.center => -totalWidth * 0.5,
      CladogramTextAnchor.end => -totalWidth,
    };

    // Optical central baseline offset matching SVG `dy="0.32em"` /
    // `dominant-baseline="central"` across both hemispheres.
    final baselineY = -label.fontSize * 0.32;

    final matrix = Matrix4.translationValues(label.x, h - label.y, 0.0);
    if (label.angleRad.abs() > 1e-5) {
      matrix.rotateZ(-label.angleRad);
    }

    g
      ..saveContext()
      ..setTransform(matrix);

    // Optional crisp white halo outline behind internal clade labels
    // (`paint-order: stroke fill`). Note: `package:pdf`'s `setFont()` omits
    // `0 Tr` when `mode == fill`, so we MUST call `g.reset()` (`0 Tr`) after
    // stroking so the filled text pass actually fills instead of re-stroking
    // in white!
    if (label.haloColorArgb != null && label.haloWidthPt > 0) {
      g
        ..saveContext()
        ..setStrokeColor(_pdfColor(label.haloColorArgb!))
        ..setLineWidth(label.haloWidthPt)
        ..setLineJoin(PdfLineJoin.round)
        ..setLineCap(PdfLineCap.round);
      var cursorX = startX;
      for (final run in prepared) {
        g.drawString(
          run.font,
          run.fontSize,
          run.text,
          cursorX,
          baselineY,
          mode: PdfTextRenderingMode.stroke,
        );
        cursorX += run.width;
      }
      g
        ..restoreContext()
        ..reset();
    }

    var cursorX = startX;
    for (final run in prepared) {
      g
        ..setFillColor(_pdfColor(run.colorArgb))
        ..drawString(
          run.font,
          run.fontSize,
          run.text,
          cursorX,
          baselineY,
          mode: PdfTextRenderingMode.fill,
        );
      cursorX += run.width;
    }

    g.restoreContext();
  }

  static PdfColor _pdfColor(int argb) {
    final a = ((argb >> 24) & 0xFF) / 255.0;
    final r = ((argb >> 16) & 0xFF) / 255.0;
    final g = ((argb >> 8) & 0xFF) / 255.0;
    final b = (argb & 0xFF) / 255.0;
    return PdfColor(r, g, b, a);
  }

  static _PdfFontSet _loadFonts(
    PdfDocument doc, {
    required bool allowSystemFonts,
    required bool needsItalic,
    required bool needsBold,
    required bool needsBoldItalic,
    CladogramFontBundle? bundledFonts,
  }) {
    if (allowSystemFonts) {
      final candidateSets = <(String, String, String, String)>[];
      if (Platform.isWindows) {
        final winDir = Platform.environment['WINDIR'] ?? r'C:\Windows';
        final fontsDir = '$winDir\\Fonts';
        candidateSets.addAll([
          (
            '$fontsDir\\segoeui.ttf',
            '$fontsDir\\segoeuii.ttf',
            '$fontsDir\\segoeuib.ttf',
            '$fontsDir\\segoeuiz.ttf',
          ),
          (
            '$fontsDir\\arial.ttf',
            '$fontsDir\\ariali.ttf',
            '$fontsDir\\arialbd.ttf',
            '$fontsDir\\arialbi.ttf',
          ),
        ]);
      } else if (Platform.isMacOS) {
        candidateSets.addAll(const [
          (
            '/System/Library/Fonts/Supplemental/Arial.ttf',
            '/System/Library/Fonts/Supplemental/Arial Italic.ttf',
            '/System/Library/Fonts/Supplemental/Arial Bold.ttf',
            '/System/Library/Fonts/Supplemental/Arial Bold Italic.ttf',
          ),
          (
            '/Library/Fonts/Arial.ttf',
            '/Library/Fonts/Arial Italic.ttf',
            '/Library/Fonts/Arial Bold.ttf',
            '/Library/Fonts/Arial Bold Italic.ttf',
          ),
          (
            '/System/Library/Fonts/Supplemental/Verdana.ttf',
            '/System/Library/Fonts/Supplemental/Verdana Italic.ttf',
            '/System/Library/Fonts/Supplemental/Verdana Bold.ttf',
            '/System/Library/Fonts/Supplemental/Verdana Bold Italic.ttf',
          ),
          (
            '/System/Library/Fonts/Supplemental/Trebuchet MS.ttf',
            '/System/Library/Fonts/Supplemental/Trebuchet MS Italic.ttf',
            '/System/Library/Fonts/Supplemental/Trebuchet MS Bold.ttf',
            '/System/Library/Fonts/Supplemental/Trebuchet MS Bold Italic.ttf',
          ),
        ]);
      } else if (Platform.isAndroid) {
        candidateSets.addAll(const [
          (
            '/system/fonts/Roboto-Regular.ttf',
            '/system/fonts/Roboto-Italic.ttf',
            '/system/fonts/Roboto-Bold.ttf',
            '/system/fonts/Roboto-BoldItalic.ttf',
          ),
        ]);
      } else if (Platform.isLinux) {
        candidateSets.addAll(const [
          (
            '/usr/share/fonts/truetype/liberation/LiberationSans-Regular.ttf',
            '/usr/share/fonts/truetype/liberation/LiberationSans-Italic.ttf',
            '/usr/share/fonts/truetype/liberation/LiberationSans-Bold.ttf',
            '/usr/share/fonts/truetype/liberation/LiberationSans-BoldItalic.ttf',
          ),
          (
            '/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf',
            '/usr/share/fonts/truetype/dejavu/DejaVuSans-Oblique.ttf',
            '/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf',
            '/usr/share/fonts/truetype/dejavu/DejaVuSans-BoldOblique.ttf',
          ),
        ]);
      }
      for (final (regPath, italPath, boldPath, boldItalPath) in candidateSets) {
        final loaded = _tryLoadTtfSet(
          doc,
          regularPath: regPath,
          italicPath: italPath,
          boldPath: boldPath,
          boldItalicPath: boldItalPath,
          needsItalic: needsItalic,
          needsBold: needsBold,
          needsBoldItalic: needsBoldItalic,
        );
        if (loaded != null) {
          return loaded;
        }
      }
    }

    if (bundledFonts != null) {
      final loaded = _tryLoadTtfBytesSet(
        doc,
        regBytes: bundledFonts.regular,
        italBytes: bundledFonts.italic,
        boldBytes: bundledFonts.bold,
        biBytes: bundledFonts.boldItalic,
        needsItalic: needsItalic,
        needsBold: needsBold,
        needsBoldItalic: needsBoldItalic,
      );
      if (loaded != null) {
        return loaded;
      }
    }

    return _PdfFontSet(
      regular: PdfFont.helvetica(doc),
      italic: PdfFont.helveticaOblique(doc),
      bold: PdfFont.helveticaBold(doc),
      boldItalic: PdfFont.helveticaBoldOblique(doc),
      supportsUnicode: false,
    );
  }

  static final Map<String, Uint8List> _fontBytesCache = {};

  static Uint8List? _readCachedFontBytes(String path) {
    final cached = _fontBytesCache[path];
    if (cached != null) return cached;
    final f = File(path);
    if (!f.existsSync()) return null;
    final bytes = f.readAsBytesSync();
    _fontBytesCache[path] = bytes;
    return bytes;
  }

  static bool _bytesIdentical(Uint8List a, Uint8List b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  static _PdfFontSet? _tryLoadTtfBytesSet(
    PdfDocument doc, {
    required Uint8List regBytes,
    required Uint8List? italBytes,
    required Uint8List? boldBytes,
    required Uint8List? biBytes,
    required bool needsItalic,
    required bool needsBold,
    required bool needsBoldItalic,
  }) {
    try {
      if (hasOpenTypeFvarTable(regBytes)) return null;
      if (needsItalic) {
        if (italBytes == null ||
            hasOpenTypeFvarTable(italBytes) ||
            _bytesIdentical(regBytes, italBytes)) {
          return null;
        }
      }
      if (needsBold) {
        if (boldBytes == null ||
            hasOpenTypeFvarTable(boldBytes) ||
            _bytesIdentical(regBytes, boldBytes)) {
          return null;
        }
      }
      if (needsBoldItalic) {
        if (biBytes == null ||
            hasOpenTypeFvarTable(biBytes) ||
            _bytesIdentical(regBytes, biBytes)) {
          return null;
        }
      }

      PdfTtfFont fromBytes(Uint8List bytes) {
        return PdfTtfFont(doc, ByteData.sublistView(bytes));
      }

      final regular = fromBytes(regBytes);
      final italic = needsItalic ? fromBytes(italBytes!) : regular;
      final bold = needsBold ? fromBytes(boldBytes!) : regular;
      final boldItalic = needsBoldItalic ? fromBytes(biBytes!) : bold;

      return _PdfFontSet(
        regular: regular,
        italic: italic,
        bold: bold,
        boldItalic: boldItalic,
        supportsUnicode: true,
      );
    } catch (_) {
      return null;
    }
  }

  static _PdfFontSet? _tryLoadTtfSet(
    PdfDocument doc, {
    required String regularPath,
    required String italicPath,
    required String boldPath,
    required String boldItalicPath,
    required bool needsItalic,
    required bool needsBold,
    required bool needsBoldItalic,
  }) {
    final regBytes = _readCachedFontBytes(regularPath);
    if (regBytes == null) return null;
    final italBytes = needsItalic ? _readCachedFontBytes(italicPath) : null;
    if (needsItalic && italBytes == null) return null;
    final boldBytes = needsBold ? _readCachedFontBytes(boldPath) : null;
    if (needsBold && boldBytes == null) return null;
    final biBytes =
        needsBoldItalic ? _readCachedFontBytes(boldItalicPath) : null;
    if (needsBoldItalic && biBytes == null) return null;

    return _tryLoadTtfBytesSet(
      doc,
      regBytes: regBytes,
      italBytes: italBytes,
      boldBytes: boldBytes,
      biBytes: biBytes,
      needsItalic: needsItalic,
      needsBold: needsBold,
      needsBoldItalic: needsBoldItalic,
    );
  }
}

class _PdfFontSet {
  const _PdfFontSet({
    required this.regular,
    required this.italic,
    required this.bold,
    required this.boldItalic,
    required this.supportsUnicode,
  });

  final PdfFont regular;
  final PdfFont italic;
  final PdfFont bold;
  final PdfFont boldItalic;
  final bool supportsUnicode;

  PdfFont select({required bool bold, required bool italic}) {
    if (bold && italic) return boldItalic;
    if (bold) return this.bold;
    if (italic) return this.italic;
    return regular;
  }

  String sanitize(String input) {
    if (supportsUnicode) return input;
    final buffer = StringBuffer();
    for (final rune in input.runes) {
      if (rune == 0x2014 || rune == 0x2013) {
        buffer.write('-');
      } else if (rune == 0x00B7 || rune == 0x2022) {
        buffer.write('|');
      } else if (rune == 0x00D7) {
        buffer.write('x');
      } else if (rune == 0x2026) {
        buffer.write('...');
      } else if (rune >= 0x20 && rune <= 0xFF) {
        buffer.writeCharCode(rune);
      } else {
        buffer.write('?');
      }
    }
    return buffer.toString();
  }
}
