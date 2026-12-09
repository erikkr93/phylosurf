import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'cladogram_models.dart';

/// Renders a [CladogramScene] into a standalone, publication-grade vector SVG
/// document with dynamic `viewBox`, true polar circular `<path>` arcs,
/// subtle clade background wedges, white halo outlines
/// (`paint-order: stroke fill`), multi-span biological typography (`<tspan>`),
/// and `dominant-baseline="central"` optical alignment across both hemispheres.
class CladogramSvgRenderer {
  const CladogramSvgRenderer._();

  static String renderToSvgString(CladogramScene scene) {
    final buf = StringBuffer();
    final w = _fmt(scene.widthPt);
    final h = _fmt(scene.heightPt);

    buf.writeln('<?xml version="1.0" encoding="UTF-8"?>');
    buf.writeln(
      '<svg xmlns="http://www.w3.org/2000/svg" '
      'viewBox="0 0 $w $h" width="${w}pt" height="${h}pt">',
    );
    buf.writeln('  <defs>');
    buf.writeln('    <style>');
    buf.writeln(
      '      text { font-family: "Segoe UI", -apple-system, BlinkMacSystemFont, '
      '"Helvetica Neue", Arial, sans-serif; }',
    );
    buf.writeln('    </style>');
    buf.writeln('  </defs>');

    // 1. Background
    buf.writeln(
      '  <rect x="0" y="0" width="$w" height="$h" '
      'fill="${_hexColor(scene.backgroundColorArgb)}"/>',
    );

    // 2. Polytypic clade background wedges & outer clade arc strips
    if (scene.sectorWedges.isNotEmpty) {
      buf.writeln('  <g id="clade-wedges">');
      for (final wedge in scene.sectorWedges) {
        _writeSectorWedge(buf, wedge);
      }
      buf.writeln('  </g>');
    }

    // 3. Header & footer chrome
    if (scene.showHeaderAndFooter) {
      buf.writeln('  <g id="chrome">');
      _writeHeaderAndFooter(buf, scene);
      buf.writeln('  </g>');
    }

    // 4. Branches (lines, cubic Beziers, circular arcs)
    buf.writeln(
      '  <g id="branches" fill="none" stroke-linecap="round" '
      'stroke-linejoin="round">',
    );
    var segIdx = 0;
    while (segIdx < scene.segments.length) {
      final seg = scene.segments[segIdx];
      if (!seg.isChainable) {
        _writeSegment(buf, seg);
        segIdx++;
        continue;
      }

      var curX = seg.endX;
      var curY = seg.endY;
      var endIdx = segIdx + 1;
      while (endIdx < scene.segments.length) {
        final next = scene.segments[endIdx];
        if (!next.isChainable ||
            next.colorArgb != seg.colorArgb ||
            (next.strokeWidth - seg.strokeWidth).abs() >= 1e-4 ||
            next.dashed != seg.dashed ||
            (next.startX - curX).abs() >= 1e-2 ||
            (next.startY - curY).abs() >= 1e-2) {
          break;
        }
        curX = next.endX;
        curY = next.endY;
        endIdx++;
      }

      final stroke = _hexColor(seg.colorArgb);
      final sw = _fmt(seg.strokeWidth);
      final dashAttr = seg.dashed ? ' stroke-dasharray="2 2"' : '';

      if (endIdx - segIdx == 1 && seg.kind == CladogramSegmentKind.line) {
        buf.writeln(
          '    <line x1="${_fmt(seg.x1)}" y1="${_fmt(seg.y1)}" '
          'x2="${_fmt(seg.x2)}" y2="${_fmt(seg.y2)}" '
          'stroke="$stroke" stroke-width="$sw"$dashAttr/>',
        );
      } else {
        final d = StringBuffer()
          ..write('M ${_fmt(seg.startX)} ${_fmt(seg.startY)}');
        for (var k = segIdx; k < endIdx; k++) {
          final s = scene.segments[k];
          if (s.kind == CladogramSegmentKind.line) {
            d.write(' L ${_fmt(s.x2)} ${_fmt(s.y2)}');
          } else {
            d.write(
              ' C ${_fmt(s.cx1)} ${_fmt(s.cy1)}, '
              '${_fmt(s.cx2)} ${_fmt(s.cy2)}, '
              '${_fmt(s.x2)} ${_fmt(s.y2)}',
            );
          }
        }
        buf.writeln(
          '    <path d="$d" stroke="$stroke" stroke-width="$sw"$dashAttr/>',
        );
      }
      segIdx = endIdx;
    }
    buf.writeln('  </g>');

    // 5. Node dots
    if (scene.dots.isNotEmpty) {
      buf.writeln('  <g id="nodes">');
      for (final dot in scene.dots) {
        if (dot.radius <= 0) continue;
        buf.writeln(
          '    <circle cx="${_fmt(dot.x)}" cy="${_fmt(dot.y)}" '
          'r="${_fmt(dot.radius)}" fill="${_hexColor(dot.colorArgb)}"/>',
        );
      }
      buf.writeln('  </g>');
    }

    // 6. Labels
    buf.writeln('  <g id="labels">');
    for (final label in scene.labels) {
      _writeLabel(buf, label);
    }
    buf.writeln('  </g>');

    buf.writeln('</svg>');
    return buf.toString();
  }

  static Uint8List renderToUtf8Bytes(CladogramScene scene) {
    return Uint8List.fromList(utf8.encode(renderToSvgString(scene)));
  }

  static void _writeSectorWedge(StringBuffer buf, CladogramSectorWedge wedge) {
    final sweep = wedge.sweepAngleRad;
    if (sweep.abs() < 1e-5 || wedge.outerRadius <= wedge.innerRadius) return;

    final cx = wedge.centerX;
    final cy = wedge.centerY;
    final rIn = wedge.innerRadius;
    final rOut = wedge.outerRadius;
    final a0 = wedge.startAngleRad;
    final a1 = a0 + sweep;
    final isNearFullCircle = sweep.abs() >= 2.0 * math.pi - 1e-3;
    final aMid = a0 + sweep * 0.5;
    final halfLargeArc = (sweep * 0.5).abs() > math.pi ? 1 : 0;
    final largeArc = sweep.abs() > math.pi ? 1 : 0;
    final sweepFlag = sweep >= 0 ? 1 : 0;

    final ox0 = cx + rOut * math.cos(a0);
    final oy0 = cy + rOut * math.sin(a0);
    final ox1 = cx + rOut * math.cos(a1);
    final oy1 = cy + rOut * math.sin(a1);

    final pathBuf = StringBuffer()..write('M ${_fmt(ox0)} ${_fmt(oy0)} ');
    if (isNearFullCircle) {
      final omx = cx + rOut * math.cos(aMid);
      final omy = cy + rOut * math.sin(aMid);
      pathBuf
        ..write(
          'A ${_fmt(rOut)} ${_fmt(rOut)} 0 $halfLargeArc $sweepFlag '
          '${_fmt(omx)} ${_fmt(omy)} ',
        )
        ..write(
          'A ${_fmt(rOut)} ${_fmt(rOut)} 0 $halfLargeArc $sweepFlag '
          '${_fmt(ox1)} ${_fmt(oy1)} ',
        );
    } else {
      pathBuf.write(
        'A ${_fmt(rOut)} ${_fmt(rOut)} 0 $largeArc $sweepFlag '
        '${_fmt(ox1)} ${_fmt(oy1)} ',
      );
    }

    if (rIn > 0.2) {
      final ix1 = cx + rIn * math.cos(a1);
      final iy1 = cy + rIn * math.sin(a1);
      final ix0 = cx + rIn * math.cos(a0);
      final iy0 = cy + rIn * math.sin(a0);
      final revSweepFlag = sweep >= 0 ? 0 : 1;
      pathBuf.write('L ${_fmt(ix1)} ${_fmt(iy1)} ');
      if (isNearFullCircle) {
        final imx = cx + rIn * math.cos(aMid);
        final imy = cy + rIn * math.sin(aMid);
        pathBuf
          ..write(
            'A ${_fmt(rIn)} ${_fmt(rIn)} 0 $halfLargeArc $revSweepFlag '
            '${_fmt(imx)} ${_fmt(imy)} ',
          )
          ..write(
            'A ${_fmt(rIn)} ${_fmt(rIn)} 0 $halfLargeArc $revSweepFlag '
            '${_fmt(ix0)} ${_fmt(iy0)} Z',
          );
      } else {
        pathBuf.write(
          'A ${_fmt(rIn)} ${_fmt(rIn)} 0 $largeArc $revSweepFlag '
          '${_fmt(ix0)} ${_fmt(iy0)} Z',
        );
      }
    } else {
      pathBuf.write('L ${_fmt(cx)} ${_fmt(cy)} Z');
    }

    buf.writeln(
      '    <path d="$pathBuf" fill="${_hexColor(wedge.fillColorArgb)}" '
      'stroke="none"/>',
    );

    if (wedge.outerArcColorArgb != null &&
        wedge.outerArcRadius != null &&
        wedge.outerArcWidth > 0) {
      final ar = wedge.outerArcRadius!;
      final ax0 = cx + ar * math.cos(a0);
      final ay0 = cy + ar * math.sin(a0);
      final ax1 = cx + ar * math.cos(a1);
      final ay1 = cy + ar * math.sin(a1);
      if (isNearFullCircle) {
        final amx = cx + ar * math.cos(aMid);
        final amy = cy + ar * math.sin(aMid);
        buf.writeln(
          '    <path d="M ${_fmt(ax0)} ${_fmt(ay0)} '
          'A ${_fmt(ar)} ${_fmt(ar)} 0 $halfLargeArc $sweepFlag '
          '${_fmt(amx)} ${_fmt(amy)} '
          'A ${_fmt(ar)} ${_fmt(ar)} 0 $halfLargeArc $sweepFlag '
          '${_fmt(ax1)} ${_fmt(ay1)}" fill="none" '
          'stroke="${_hexColor(wedge.outerArcColorArgb!)}" '
          'stroke-width="${_fmt(wedge.outerArcWidth)}" stroke-linecap="round"/>',
        );
      } else {
        buf.writeln(
          '    <path d="M ${_fmt(ax0)} ${_fmt(ay0)} '
          'A ${_fmt(ar)} ${_fmt(ar)} 0 $largeArc $sweepFlag '
          '${_fmt(ax1)} ${_fmt(ay1)}" fill="none" '
          'stroke="${_hexColor(wedge.outerArcColorArgb!)}" '
          'stroke-width="${_fmt(wedge.outerArcWidth)}" stroke-linecap="round"/>',
        );
      }
    }
  }

  static void _writeHeaderAndFooter(StringBuffer buf, CladogramScene scene) {
    final margin = scene.marginPt;
    final hf = scene.fittedHeaderFooterFonts;
    final titleFont = hf.titlePt;
    final subtitleFont = hf.subtitlePt;
    final footerFont = hf.footerPt;

    buf.writeln(
      '    <text x="${_fmt(margin)}" y="${_fmt(margin + titleFont * 0.95)}" '
      'font-size="${_fmt(titleFont)}" font-weight="700" fill="#0f172a">'
      '${_escapeXml(scene.titleText)}</text>',
    );
    buf.writeln(
      '    <text x="${_fmt(margin)}" y="${_fmt(margin + titleFont * 1.95)}" '
      'font-size="${_fmt(subtitleFont)}" fill="#475569">'
      '${_escapeXml(scene.subtitleText)}</text>',
    );
    buf.writeln(
      '    <line x1="${_fmt(margin)}" y1="${_fmt(scene.headerRuleY)}" '
      'x2="${_fmt(scene.widthPt - margin)}" y2="${_fmt(scene.headerRuleY)}" '
      'stroke="${_hexColor(scene.dividerColorArgb)}" stroke-width="0.6"/>',
    );
    buf.writeln(
      '    <line x1="${_fmt(margin)}" y1="${_fmt(scene.footerRuleY)}" '
      'x2="${_fmt(scene.widthPt - margin)}" y2="${_fmt(scene.footerRuleY)}" '
      'stroke="${_hexColor(scene.dividerColorArgb)}" stroke-width="0.5"/>',
    );

    final footerY = scene.footerRuleY + footerFont * 1.25;
    buf.writeln(
      '    <text x="${_fmt(margin)}" y="${_fmt(footerY)}" '
      'font-size="${_fmt(footerFont)}" fill="#64748b">'
      '${_escapeXml(scene.footerLeftText)}</text>',
    );
    buf.writeln(
      '    <text x="${_fmt(scene.widthPt - margin)}" y="${_fmt(footerY)}" '
      'font-size="${_fmt(footerFont)}" fill="#64748b" text-anchor="end">'
      '${_escapeXml(scene.footerRightText)}</text>',
    );
  }

  static void _writeSegment(StringBuffer buf, CladogramPathSegment seg) {
    final stroke = _hexColor(seg.colorArgb);
    final sw = _fmt(seg.strokeWidth);
    final dashAttr = seg.dashed ? ' stroke-dasharray="2 2"' : '';

    switch (seg.kind) {
      case CladogramSegmentKind.line:
        buf.writeln(
          '    <line x1="${_fmt(seg.x1)}" y1="${_fmt(seg.y1)}" '
          'x2="${_fmt(seg.x2)}" y2="${_fmt(seg.y2)}" '
          'stroke="$stroke" stroke-width="$sw"$dashAttr/>',
        );
      case CladogramSegmentKind.cubicBezier:
        buf.writeln(
          '    <path d="M ${_fmt(seg.x1)} ${_fmt(seg.y1)} '
          'C ${_fmt(seg.cx1)} ${_fmt(seg.cy1)}, '
          '${_fmt(seg.cx2)} ${_fmt(seg.cy2)}, '
          '${_fmt(seg.x2)} ${_fmt(seg.y2)}" '
          'stroke="$stroke" stroke-width="$sw"$dashAttr/>',
        );
      case CladogramSegmentKind.arc:
        if (seg.radius <= 0 || seg.sweepAngleRad.abs() < 1e-6) return;
        // Split full-circle arcs into two halves because SVG arc endpoints
        // cannot coincide for a 360-degree arc.
        final sweep = seg.sweepAngleRad;
        if (sweep.abs() >= 2.0 * math.pi - 1e-3) {
          final midAngle = seg.startAngleRad + sweep * 0.5;
          _writeSingleSvgArc(
            buf,
            cx: seg.centerX,
            cy: seg.centerY,
            r: seg.radius,
            a0: seg.startAngleRad,
            sweep: sweep * 0.5,
            stroke: stroke,
            sw: sw,
            dashAttr: dashAttr,
          );
          _writeSingleSvgArc(
            buf,
            cx: seg.centerX,
            cy: seg.centerY,
            r: seg.radius,
            a0: midAngle,
            sweep: sweep * 0.5,
            stroke: stroke,
            sw: sw,
            dashAttr: dashAttr,
          );
        } else {
          _writeSingleSvgArc(
            buf,
            cx: seg.centerX,
            cy: seg.centerY,
            r: seg.radius,
            a0: seg.startAngleRad,
            sweep: sweep,
            stroke: stroke,
            sw: sw,
            dashAttr: dashAttr,
          );
        }
    }
  }

  static void _writeSingleSvgArc(
    StringBuffer buf, {
    required double cx,
    required double cy,
    required double r,
    required double a0,
    required double sweep,
    required String stroke,
    required String sw,
    required String dashAttr,
  }) {
    final a1 = a0 + sweep;
    final x0 = cx + r * math.cos(a0);
    final y0 = cy + r * math.sin(a0);
    final x1 = cx + r * math.cos(a1);
    final y1 = cy + r * math.sin(a1);
    final largeArc = sweep.abs() > math.pi ? 1 : 0;
    final sweepFlag = sweep >= 0 ? 1 : 0;
    buf.writeln(
      '    <path d="M ${_fmt(x0)} ${_fmt(y0)} '
      'A ${_fmt(r)} ${_fmt(r)} 0 $largeArc $sweepFlag '
      '${_fmt(x1)} ${_fmt(y1)}" stroke="$stroke" stroke-width="$sw"$dashAttr/>',
    );
  }

  static void _writeLabel(StringBuffer buf, CladogramLabel label) {
    final spans = label.resolvedSpans;
    if (spans.isEmpty) return;

    final anchor = switch (label.textAnchor) {
      CladogramTextAnchor.start => 'start',
      CladogramTextAnchor.center => 'middle',
      CladogramTextAnchor.end => 'end',
    };

    final deg = label.angleRad * 180.0 / math.pi;
    final transform = label.angleRad.abs() > 1e-4
        ? 'translate(${_fmt(label.x)}, ${_fmt(label.y)}) rotate(${_fmt(deg)})'
        : 'translate(${_fmt(label.x)}, ${_fmt(label.y)})';

    // Universal SVG 1.1 two-pass halo (stroke pass behind clean fill pass).
    if (label.haloColorArgb != null && label.haloWidthPt > 0) {
      buf.write(
        '    <text transform="$transform" text-anchor="$anchor" '
        'dominant-baseline="central" font-size="${_fmt(label.fontSize)}" '
        'fill="none" stroke="${_hexColor(label.haloColorArgb!)}" '
        'stroke-width="${_fmt(label.haloWidthPt)}" '
        'stroke-linejoin="round" stroke-linecap="round">',
      );
      for (final span in spans) {
        if (span.text.isEmpty) continue;
        final attrs = StringBuffer();
        if (span.italic) attrs.write(' font-style="italic"');
        if (span.bold) attrs.write(' font-weight="700"');
        if ((span.fontSizeScale - 1.0).abs() > 1e-3) {
          attrs.write(' font-size="${_fmt(label.fontSize * span.fontSizeScale)}"');
        }
        buf.write('<tspan$attrs>${_escapeXml(span.text)}</tspan>');
      }
      buf.writeln('</text>');
    }

    buf.write(
      '    <text transform="$transform" text-anchor="$anchor" '
      'dominant-baseline="central" font-size="${_fmt(label.fontSize)}">',
    );

    for (final span in spans) {
      if (span.text.isEmpty) continue;
      final attrs = StringBuffer()..write(' fill="${_hexColor(span.colorArgb)}"');
      if (span.italic) attrs.write(' font-style="italic"');
      if (span.bold) attrs.write(' font-weight="700"');
      if ((span.fontSizeScale - 1.0).abs() > 1e-3) {
        attrs.write(' font-size="${_fmt(label.fontSize * span.fontSizeScale)}"');
      }
      buf.write('<tspan$attrs>${_escapeXml(span.text)}</tspan>');
    }

    buf.writeln('</text>');
  }

  static String _hexColor(int argb) {
    final rgb = argb & 0x00FFFFFF;
    return '#${rgb.toRadixString(16).padLeft(6, '0')}';
  }

  static String _fmt(double value) {
    final s = value.toStringAsFixed(2);
    if (s.endsWith('.00')) return s.substring(0, s.length - 3);
    if (s.endsWith('0')) return s.substring(0, s.length - 1);
    return s;
  }

  static String _escapeXml(String input) {
    final buf = StringBuffer();
    for (final codeUnit in input.codeUnits) {
      if (codeUnit < 0x20 &&
          codeUnit != 0x09 &&
          codeUnit != 0x0A &&
          codeUnit != 0x0D) {
        continue;
      }
      switch (codeUnit) {
        case 0x26:
          buf.write('&amp;');
        case 0x3C:
          buf.write('&lt;');
        case 0x3E:
          buf.write('&gt;');
        case 0x22:
          buf.write('&quot;');
        case 0x27:
          buf.write('&#39;');
        default:
          buf.writeCharCode(codeUnit);
      }
    }
    return buf.toString();
  }
}
