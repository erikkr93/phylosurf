import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import '../export/cladogram_models.dart';
import '../export/taxon_typography.dart';

/// Paints a pre-computed [CladogramScene] directly on a Flutter [Canvas],
/// matching the true-vector PDF and SVG output 1:1.
class CladogramPreviewPainter extends CustomPainter {
  const CladogramPreviewPainter({
    required this.scene,
    this.zoomScale = 1.0,
    ValueListenable<Matrix4>? transformListenable,
    this.viewportSize = Size.zero,
    this.sheetOffset = Offset.zero,
  })  : transformListenable = transformListenable,
        super(repaint: transformListenable);

  final CladogramScene scene;
  final double zoomScale;
  final ValueListenable<Matrix4>? transformListenable;
  final Size viewportSize;
  final Offset sheetOffset;

  static CladogramScene? _cachedScene;
  static _CachedPreviewGeometry? _cachedGeometry;

  static void clearCache() {
    _cachedScene = null;
    _cachedGeometry = null;
  }

  static _CachedPreviewGeometry _geometryFor(CladogramScene scene) {
    if (identical(_cachedScene, scene) && _cachedGeometry != null) {
      return _cachedGeometry!;
    }
    final built = _CachedPreviewGeometry.fromScene(scene);
    _cachedScene = scene;
    _cachedGeometry = built;
    return built;
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 ||
        size.height <= 0 ||
        scene.widthPt <= 0 ||
        scene.heightPt <= 0) {
      return;
    }

    final scaleX = size.width / scene.widthPt;
    final scaleY = size.height / scene.heightPt;
    final fitScale = math.min(scaleX, scaleY);
    final effectiveZoom =
        transformListenable?.value.getMaxScaleOnAxis() ?? zoomScale;
    final effectiveScreenScale = fitScale * effectiveZoom;
    final geometry = _geometryFor(scene);
    final visibleSceneRect = _computeVisibleSceneRect(scaleX, scaleY);

    canvas.save();
    canvas.scale(scaleX, scaleY);

    // 1. Paper background
    canvas.drawRect(
      Rect.fromLTWH(0, 0, scene.widthPt, scene.heightPt),
      Paint()..color = Color(scene.backgroundColorArgb),
    );

    // 2. Subtle polytypic clade background sector wedges & outer clade arc strips
    if (geometry.wedges.isNotEmpty) {
      final wedgeFillPaint = Paint()
        ..style = PaintingStyle.fill
        ..isAntiAlias = true;
      final wedgeArcPaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..isAntiAlias = true;

      for (final wedge in geometry.wedges) {
        wedgeFillPaint.color = Color(wedge.fillColorArgb);
        canvas.drawPath(wedge.fillPath, wedgeFillPaint);

        if (wedge.outerArcRect != null && wedge.outerArcColorArgb != null) {
          wedgeArcPaint
            ..color = Color(wedge.outerArcColorArgb!)
            ..strokeWidth = wedge.outerArcWidth;
          canvas.drawArc(
            wedge.outerArcRect!,
            wedge.startAngleRad,
            wedge.sweepAngleRad,
            false,
            wedgeArcPaint,
          );
        }
      }
    }

    // 3. Header and footer chrome
    if (scene.showHeaderAndFooter) {
      _paintHeaderAndFooter(canvas);
    }

    // 4. Style-batched vector branch segments
    final strokePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true;

    for (final batch in geometry.strokeBatches) {
      strokePaint
        ..color = Color(batch.colorArgb)
        ..strokeWidth = batch.strokeWidth;
      canvas.drawPath(batch.path, strokePaint);
    }

    // 5. Node dots
    final fillPaint = Paint()
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;

    for (final dot in scene.dots) {
      if (dot.radius <= 0) continue;
      fillPaint.color = Color(dot.colorArgb);
      canvas.drawCircle(Offset(dot.x, dot.y), dot.radius, fillPaint);
    }

    // 6. Labels (with smart level-of-detail decimation when zoomed far out on
    // very large trees and viewport frustum culling so the UI stays smooth).
    final labels = scene.labels;
    final estWidths = geometry.labelEstWidths;
    final sampleStep = _computeLabelStride(labels.length, effectiveScreenScale);

    for (var i = 0; i < labels.length; i++) {
      final label = labels[i];
      if (sampleStep > 1 && label.priority > 0 && (i % sampleStep != 0)) {
        continue;
      }
      if (label.fontSize * effectiveScreenScale < 1.35 && labels.length > 400) {
        continue;
      }
      if (visibleSceneRect != null) {
        final r = estWidths[i] + label.fontSize + 4.0;
        if (label.x + r < visibleSceneRect.left ||
            label.x - r > visibleSceneRect.right ||
            label.y + r < visibleSceneRect.top ||
            label.y - r > visibleSceneRect.bottom) {
          continue;
        }
      }
      _paintLabel(canvas, label);
    }

    canvas.restore();
  }

  Rect? _computeVisibleSceneRect(double scaleX, double scaleY) {
    final listenable = transformListenable;
    if (listenable == null ||
        viewportSize.width <= 0 ||
        viewportSize.height <= 0 ||
        scaleX <= 0 ||
        scaleY <= 0) {
      return null;
    }

    final inv = Matrix4.zero();
    final det = inv.copyInverse(listenable.value);
    if (det == 0.0 || !det.isFinite) {
      return null;
    }

    final vw = viewportSize.width;
    final vh = viewportSize.height;

    var minX = double.infinity;
    var maxX = double.negativeInfinity;
    var minY = double.infinity;
    var maxY = double.negativeInfinity;

    void includeCorner(double vx, double vy) {
      final childPt = _transformPoint(inv, vx, vy);
      final sx = (childPt.dx - sheetOffset.dx) / scaleX;
      final sy = (childPt.dy - sheetOffset.dy) / scaleY;
      if (sx < minX) minX = sx;
      if (sx > maxX) maxX = sx;
      if (sy < minY) minY = sy;
      if (sy > maxY) maxY = sy;
    }

    includeCorner(0.0, 0.0);
    includeCorner(vw, 0.0);
    includeCorner(0.0, vh);
    includeCorner(vw, vh);

    return Rect.fromLTRB(minX, minY, maxX, maxY).inflate(48.0);
  }

  static Offset _transformPoint(Matrix4 m, double x, double y) {
    final s = m.storage;
    final tx = s[0] * x + s[4] * y + s[12];
    final ty = s[1] * x + s[5] * y + s[13];
    final tw = s[3] * x + s[7] * y + s[15];
    if (tw != 0.0 && (tw - 1.0).abs() > 1e-9) {
      return Offset(tx / tw, ty / tw);
    }
    return Offset(tx, ty);
  }

  int _computeLabelStride(int totalLabels, double effectiveScreenScale) {
    if (totalLabels <= 450) return 1;
    final approxFontPx = scene.stats.effectiveFontSizePt * effectiveScreenScale;
    if (approxFontPx >= 4.2) return 1;
    return math.max(1, (totalLabels / 360).ceil());
  }

  void _paintHeaderAndFooter(Canvas canvas) {
    final margin = scene.marginPt;
    final hf = scene.fittedHeaderFooterFonts;
    final titleFontSize = hf.titlePt;
    final subtitleFontSize = hf.subtitlePt;
    final footerFontSize = hf.footerPt;

    final titlePainter = TextPainter(
      text: TextSpan(
        text: scene.titleText,
        style: TextStyle(
          color: const Color(0xFF0F172A),
          fontSize: titleFontSize,
          fontWeight: FontWeight.w700,
          height: 1.15,
        ),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
      ellipsis: '…',
    )..layout(maxWidth: math.max(40.0, scene.widthPt - margin * 2));
    titlePainter.paint(canvas, Offset(margin, margin));

    final subtitlePainter = TextPainter(
      text: TextSpan(
        text: scene.subtitleText,
        style: TextStyle(
          color: const Color(0xFF475569),
          fontSize: subtitleFontSize,
          height: 1.15,
        ),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
      ellipsis: '…',
    )..layout(maxWidth: math.max(40.0, scene.widthPt - margin * 2));
    subtitlePainter.paint(
      canvas,
      Offset(margin, margin + titleFontSize * 1.18),
    );

    final dividerPaint = Paint()
      ..color = Color(scene.dividerColorArgb)
      ..strokeWidth = 0.6;
    canvas.drawLine(
      Offset(margin, scene.headerRuleY),
      Offset(scene.widthPt - margin, scene.headerRuleY),
      dividerPaint,
    );

    dividerPaint.strokeWidth = 0.5;
    canvas.drawLine(
      Offset(margin, scene.footerRuleY),
      Offset(scene.widthPt - margin, scene.footerRuleY),
      dividerPaint,
    );

    final footerY = scene.footerRuleY + 4.0;
    final footerLeftPainter = TextPainter(
      text: TextSpan(
        text: scene.footerLeftText,
        style: TextStyle(
          color: const Color(0xFF64748B),
          fontSize: footerFontSize,
          height: 1.1,
        ),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();
    footerLeftPainter.paint(canvas, Offset(margin, footerY));

    final footerRightPainter = TextPainter(
      text: TextSpan(
        text: scene.footerRightText,
        style: TextStyle(
          color: const Color(0xFF64748B),
          fontSize: footerFontSize,
          height: 1.1,
        ),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();
    footerRightPainter.paint(
      canvas,
      Offset(
        math.max(margin, scene.widthPt - margin - footerRightPainter.width),
        footerY,
      ),
    );
  }

  void _paintLabel(Canvas canvas, CladogramLabel label) {
    final resolvedSpans = label.resolvedSpans;
    if (resolvedSpans.isEmpty) return;

    final fillSpans = resolvedSpans
        .map(
          (s) => TextSpan(
            text: s.text,
            style: TextStyle(
              color: Color(s.colorArgb),
              fontSize: label.fontSize * s.fontSizeScale,
              fontStyle: s.italic ? FontStyle.italic : FontStyle.normal,
              fontWeight: s.bold ? FontWeight.w700 : FontWeight.w400,
              height: 1.0,
            ),
          ),
        )
        .toList(growable: false);

    final fillPainter = TextPainter(
      text: TextSpan(children: fillSpans),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();

    final double dx = switch (label.textAnchor) {
      CladogramTextAnchor.start => 0.0,
      CladogramTextAnchor.center => -fillPainter.width * 0.5,
      CladogramTextAnchor.end => -fillPainter.width,
    };
    final dy = -fillPainter.height * 0.5;

    canvas.save();
    canvas.translate(label.x, label.y);
    if (label.angleRad.abs() > 1e-5) {
      canvas.rotate(label.angleRad);
    }

    // Crisp halo outline behind internal clade labels (paint-order: stroke fill).
    if (label.haloColorArgb != null && label.haloWidthPt > 0) {
      final haloPaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = label.haloWidthPt
        ..strokeJoin = StrokeJoin.round
        ..strokeCap = StrokeCap.round
        ..color = Color(label.haloColorArgb!);
      final haloSpans = resolvedSpans
          .map(
            (s) => TextSpan(
              text: s.text,
              style: TextStyle(
                foreground: haloPaint,
                fontSize: label.fontSize * s.fontSizeScale,
                fontStyle: s.italic ? FontStyle.italic : FontStyle.normal,
                fontWeight: s.bold ? FontWeight.w700 : FontWeight.w400,
                height: 1.0,
              ),
            ),
          )
          .toList(growable: false);
      final haloPainter = TextPainter(
        text: TextSpan(children: haloSpans),
        textDirection: TextDirection.ltr,
        maxLines: 1,
      )..layout();
      haloPainter.paint(canvas, Offset(dx, dy));
    }

    fillPainter.paint(canvas, Offset(dx, dy));
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant CladogramPreviewPainter oldDelegate) {
    return !identical(oldDelegate.scene, scene) ||
        oldDelegate.transformListenable != transformListenable ||
        oldDelegate.viewportSize != viewportSize ||
        oldDelegate.sheetOffset != sheetOffset ||
        (oldDelegate.zoomScale - zoomScale).abs() > 0.05;
  }
}

class _CachedWedge {
  const _CachedWedge({
    required this.fillPath,
    required this.fillColorArgb,
    this.outerArcRect,
    required this.startAngleRad,
    required this.sweepAngleRad,
    this.outerArcColorArgb,
    required this.outerArcWidth,
  });

  final Path fillPath;
  final int fillColorArgb;
  final Rect? outerArcRect;
  final double startAngleRad;
  final double sweepAngleRad;
  final int? outerArcColorArgb;
  final double outerArcWidth;
}

typedef _StrokeBatchKey = (int colorArgb, double strokeWidth, bool dashed);

class _CachedStrokeBatch {
  const _CachedStrokeBatch({
    required this.colorArgb,
    required this.strokeWidth,
    required this.path,
  });

  final int colorArgb;
  final double strokeWidth;
  final Path path;
}

class _CachedPreviewGeometry {
  const _CachedPreviewGeometry({
    required this.wedges,
    required this.strokeBatches,
    required this.labelEstWidths,
  });

  factory _CachedPreviewGeometry.fromScene(CladogramScene scene) {
    final wedges = <_CachedWedge>[];
    for (final wedge in scene.sectorWedges) {
      final sweep = wedge.sweepAngleRad;
      if (sweep.abs() < 1e-5 || wedge.outerRadius <= wedge.innerRadius) {
        continue;
      }

      final center = Offset(wedge.centerX, wedge.centerY);
      final outerRect =
          Rect.fromCircle(center: center, radius: wedge.outerRadius);
      final innerRect =
          Rect.fromCircle(center: center, radius: wedge.innerRadius);
      final aStart = wedge.startAngleRad;
      final aEnd = aStart + sweep;

      final path = Path()
        ..moveTo(
          wedge.centerX + wedge.outerRadius * math.cos(aStart),
          wedge.centerY + wedge.outerRadius * math.sin(aStart),
        )
        ..arcTo(outerRect, aStart, sweep, false);

      if (wedge.innerRadius > 0.2) {
        path
          ..lineTo(
            wedge.centerX + wedge.innerRadius * math.cos(aEnd),
            wedge.centerY + wedge.innerRadius * math.sin(aEnd),
          )
          ..arcTo(innerRect, aEnd, -sweep, false);
      } else {
        path.lineTo(wedge.centerX, wedge.centerY);
      }
      path.close();

      Rect? outerArcRect;
      if (wedge.outerArcColorArgb != null &&
          wedge.outerArcRadius != null &&
          wedge.outerArcWidth > 0) {
        outerArcRect = Rect.fromCircle(
          center: center,
          radius: wedge.outerArcRadius!,
        );
      }

      wedges.add(
        _CachedWedge(
          fillPath: path,
          fillColorArgb: wedge.fillColorArgb,
          outerArcRect: outerArcRect,
          startAngleRad: aStart,
          sweepAngleRad: sweep,
          outerArcColorArgb: wedge.outerArcColorArgb,
          outerArcWidth: wedge.outerArcWidth,
        ),
      );
    }

    final pathByStyle = <_StrokeBatchKey, Path>{};
    for (final seg in scene.segments) {
      if (seg.kind == CladogramSegmentKind.arc &&
          (seg.radius <= 0 || seg.sweepAngleRad.abs() <= 1e-6)) {
        continue;
      }
      final key = (seg.colorArgb, seg.strokeWidth, seg.dashed);
      final target = pathByStyle.putIfAbsent(key, Path.new);
      if (seg.dashed) {
        _addDashedSegment(target, seg);
      } else {
        _addSegmentToPath(target, seg);
      }
    }

    final strokeBatches = pathByStyle.entries
        .map(
          (e) => _CachedStrokeBatch(
            colorArgb: e.key.$1,
            strokeWidth: e.key.$2,
            path: e.value,
          ),
        )
        .toList(growable: false);

    final labelEstWidths = List<double>.generate(
      scene.labels.length,
      (i) => TaxonTypography.estimateSpansWidth(
        scene.labels[i].resolvedSpans,
        scene.labels[i].fontSize,
      ),
      growable: false,
    );

    return _CachedPreviewGeometry(
      wedges: wedges,
      strokeBatches: strokeBatches,
      labelEstWidths: labelEstWidths,
    );
  }

  final List<_CachedWedge> wedges;
  final List<_CachedStrokeBatch> strokeBatches;
  final List<double> labelEstWidths;

  static void _addSegmentToPath(Path path, CladogramPathSegment seg) {
    switch (seg.kind) {
      case CladogramSegmentKind.line:
        path
          ..moveTo(seg.x1, seg.y1)
          ..lineTo(seg.x2, seg.y2);
      case CladogramSegmentKind.cubicBezier:
        path
          ..moveTo(seg.x1, seg.y1)
          ..cubicTo(
            seg.cx1,
            seg.cy1,
            seg.cx2,
            seg.cy2,
            seg.x2,
            seg.y2,
          );
      case CladogramSegmentKind.arc:
        final rect = Rect.fromCircle(
          center: Offset(seg.centerX, seg.centerY),
          radius: seg.radius,
        );
        path.addArc(rect, seg.startAngleRad, seg.sweepAngleRad);
    }
  }

  static void _addDashedSegment(Path target, CladogramPathSegment seg) {
    final source = Path();
    _addSegmentToPath(source, seg);
    for (final metric in source.computeMetrics()) {
      final len = metric.length;
      var d = 0.0;
      while (d < len) {
        final end = math.min(d + 2.0, len);
        if (end > d) {
          target.addPath(metric.extractPath(d, end), Offset.zero);
        }
        d += 4.0;
      }
    }
  }
}
