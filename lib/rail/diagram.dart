import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/semantics.dart' show SemanticsProperties;
import 'package:material_ui/material_ui.dart';
import 'package:transito/models/app/app_typography.dart';
import 'network.dart';

typedef RailView = ({Offset center, double zoom});

/// Live animated values read by [DiagramPainter] per frame without rebuilding widgets.
typedef DiagramFrame = ({
  RailView view,
  double reveal,
  double emphasis,
  double pop,
  double highlight,
});

typedef _LabelMetrics = ({double width, double height, bool singleLine});

typedef _TextKey = (
  Station station,
  double size,
  bool emphasised,
  bool muted,
  TextAlign align,
  bool halo,
);

typedef _MarkerRun = ({
  List<String> codes,
  List<String> lines,
  double left,
  double right,
  double y,
  List<({String line, Offset point})> ends,
});

typedef _StationInfo = ({
  bool isLrt,
  bool interchange,
  String firstLine,
  List<String> sides,
});

/// Cached geometry and text for painting the schematic, plus hit targets from the last frame.
class Diagram {
  Diagram(this.rail) {
    final stationTracks = <(Station, String), List<List<Offset>>>{};
    final linePaths = <String, Path>{};
    final lineStations = <String, Set<Station>>{};
    final lineDegree = <(String, Station), int>{};
    int edgeCount = 0;
    double minX = double.infinity, minY = double.infinity;
    double maxX = double.negativeInfinity, maxY = double.negativeInfinity;

    for (final e in rail.geometry.entries) {
      final pts = e.value;
      final seg = e.key;
      (linePaths[seg.line] ??= Path()).addPolygon(pts, false);
      (lineStations[seg.line] ??= {})
        ..add(seg.a)
        ..add(seg.b);
      lineDegree[(seg.line, seg.a)] = (lineDegree[(seg.line, seg.a)] ?? 0) + 1;
      lineDegree[(seg.line, seg.b)] = (lineDegree[(seg.line, seg.b)] ?? 0) + 1;
      ((ends[seg.a] ??= {})[seg.line] ??= []).add(pts.first);
      ((ends[seg.b] ??= {})[seg.line] ??= []).add(pts.last);
      (stationTracks[(seg.a, seg.line)] ??= []).add(pts);
      (stationTracks[(seg.b, seg.line)] ??= []).add(pts);
      edgeCount += pts.length - 1;
      for (final p in pts) {
        if (p.dx < minX) minX = p.dx;
        if (p.dx > maxX) maxX = p.dx;
        if (p.dy < minY) minY = p.dy;
        if (p.dy > maxY) maxY = p.dy;
      }
    }

    for (final e in linePaths.entries) {
      if (_lrt.contains(e.key)) {
        _lrtTracks.add((line: e.key, path: e.value));
      } else {
        _mrtTracks.add((line: e.key, path: e.value));
      }
    }
    for (final e in lineStations.entries) {
      final l = e.key;
      _stationsByLine[l] = e.value;
      _terminiByLine[l] = {
        for (final s in e.value)
          if (s.codes.length > 1 || (lineDegree[(l, s)] ?? 0) < 2) s,
      };
    }

    // Build a flat typed-array spatial index for track edges so crossings() and lineAt()
    // run without hashing, square roots, or per-query allocations.
    _ax = Float64List(edgeCount);
    _ay = Float64List(edgeCount);
    _dx = Float64List(edgeCount);
    _dy = Float64List(edgeCount);
    _len = Float64List(edgeCount);
    _lenSq = Float64List(edgeCount);
    _edgeLine = List<String>.filled(edgeCount, '');
    _seenStamp = Int32List(edgeCount);
    if (edgeCount > 0) {
      _gridOriginX = (minX / _cell).floor();
      _gridOriginY = (minY / _cell).floor();
      _gridCols = (maxX / _cell).floor() - _gridOriginX + 1;
      _gridRows = (maxY / _cell).floor() - _gridOriginY + 1;
      final cellCount = _gridCols * _gridRows;
      final counts = Int32List(cellCount);
      final ex0 = Int32List(edgeCount);
      final ex1 = Int32List(edgeCount);
      final ey0 = Int32List(edgeCount);
      final ey1 = Int32List(edgeCount);
      int idx = 0;
      for (final e in rail.geometry.entries) {
        final pts = e.value;
        final line = e.key.line;
        for (int i = 1; i < pts.length; i++) {
          final a = pts[i - 1], b = pts[i];
          final dx = b.dx - a.dx, dy = b.dy - a.dy;
          final lenSq = dx * dx + dy * dy;
          _ax[idx] = a.dx;
          _ay[idx] = a.dy;
          _dx[idx] = dx;
          _dy[idx] = dy;
          _lenSq[idx] = lenSq;
          _len[idx] = math.sqrt(lenSq);
          _edgeLine[idx] = line;
          final x0 = (math.min(a.dx, b.dx) / _cell).floor() - _gridOriginX;
          final x1 = (math.max(a.dx, b.dx) / _cell).floor() - _gridOriginX;
          final y0 = (math.min(a.dy, b.dy) / _cell).floor() - _gridOriginY;
          final y1 = (math.max(a.dy, b.dy) / _cell).floor() - _gridOriginY;
          ex0[idx] = x0;
          ex1[idx] = x1;
          ey0[idx] = y0;
          ey1[idx] = y1;
          for (int y = y0; y <= y1; y++) {
            final row = y * _gridCols;
            for (int x = x0; x <= x1; x++) {
              counts[row + x]++;
            }
          }
          idx++;
        }
      }
      _gridStart = Int32List(cellCount + 1);
      int total = 0;
      for (int c = 0; c < cellCount; c++) {
        _gridStart[c] = total;
        total += counts[c];
      }
      _gridStart[cellCount] = total;
      _gridData = Int32List(total);
      final cursor = Int32List.fromList(_gridStart);
      for (int e = 0; e < edgeCount; e++) {
        final x0 = ex0[e], x1 = ex1[e], y0 = ey0[e], y1 = ey1[e];
        for (int y = y0; y <= y1; y++) {
          final row = y * _gridCols;
          for (int x = x0; x <= x1; x++) {
            final c = row + x;
            _gridData[cursor[c]++] = e;
          }
        }
      }
    } else {
      _gridOriginX = 0;
      _gridOriginY = 0;
      _gridCols = 0;
      _gridRows = 0;
      _gridStart = Int32List(1);
      _gridData = Int32List(0);
    }

    for (final s in rail.stations.values) {
      final allLines = [for (final c in s.codes) RailNetwork.lineOf(c)];
      _stationInfo[s] = (
        isLrt: allLines.every(_lrt.contains),
        interchange: s.codes.length > 1,
        firstLine: allLines.first,
        sides: [
          s.side,
          for (final side in _allSides)
            if (side != s.side) side,
        ],
      );
      // Each line meets the station where its track was cut, at one end or several (a loop or
      // branch); codes without track sit on their badge.
      final points = [
        for (int i = 0; i < s.codes.length; i++) ends[s]?[allLines[i]] ?? [s.badge(s.codes[i])],
      ];
      Offset mean(List<Offset> p) {
        if (p.length == 1) return p.first;
        double sx = 0, sy = 0;
        for (final pt in p) {
          sx += pt.dx;
          sy += pt.dy;
        }
        return Offset(sx / p.length, sy / p.length);
      }

      final means = [for (final p in points) mean(p)];
      final runs = [
        [0],
      ];
      for (int i = 1; i < points.length; i++) {
        // As printed, only a transfer that means tapping out splits into a marker per side.
        if (s.walk != null && (means[i] - means[runs.last.last]).distance > 7) {
          runs.add([]);
        }
        runs.last.add(i);
      }
      markers[s] = [
        for (final run in runs)
          () {
            // Level, like every printed badge, at the height where the run's lines come closest
            // together: where they cross, or alongside each other.
            final codes = [for (final i in run) s.codes[i]];
            final lines = [for (final i in run) allLines[i]];
            final heights = [for (final i in run) means[i].dy]..sort();
            final middle = heights.length.isOdd
                ? heights[heights.length ~/ 2]
                : (heights[heights.length ~/ 2 - 1] + heights[heights.length ~/ 2]) / 2;
            final segTracks = [
              for (final l in lines) stationTracks[(s, l)] ?? const <List<Offset>>[],
            ];
            // Where each line is at height [y]: on its track if it reaches it, otherwise its
            // nearest end, with how far off that end is.
            (double, double) at(int k, double y) {
              final end = means[run[k]];
              double? x;
              for (final piece in segTracks[k]) {
                for (int j = 1; j < piece.length; j++) {
                  final p = piece[j - 1], q = piece[j];
                  if ((p.dy - y) * (q.dy - y) > 0 || p.dy == q.dy) continue;
                  final cx = p.dx + (q.dx - p.dx) * (y - p.dy) / (q.dy - p.dy);
                  if (x == null || (cx - end.dx).abs() < (x - end.dx).abs()) x = cx;
                }
              }
              return x != null && (x - end.dx).abs() < 4 ? (x, 0) : (end.dx, (end.dy - y).abs());
            }

            var y = middle;
            if (run.length > 1) {
              double best = double.infinity;
              for (double t = middle - 3; t <= middle + 3; t += .05) {
                double minX = double.infinity, maxX = double.negativeInfinity, pen = 0;
                for (int k = 0; k < run.length; k++) {
                  final (fx, fd) = at(k, t);
                  if (fx < minX) minX = fx;
                  if (fx > maxX) maxX = fx;
                  pen += fd * 3;
                }
                final cost = maxX - minX + pen + (t - middle).abs() * .3;
                if (cost < best) {
                  best = cost;
                  y = t;
                }
              }
            }
            double left = double.infinity, right = double.negativeInfinity;
            if (run.length > 1) {
              for (int k = 0; k < run.length; k++) {
                final x = at(k, y).$1;
                if (x < left) left = x;
                if (x > right) right = x;
              }
            } else {
              y = means[run.first].dy;
              for (final p in points[run.first]) {
                if (p.dx < left) left = p.dx;
                if (p.dx > right) right = p.dx;
              }
            }
            // Track that already runs through the pill needs nothing more; an end that stops short
            // of it (a loop, a branch) gets a stub.
            bool reaches(Offset end, int k) =>
                (end.dy - y).abs() < .3 ||
                segTracks[k].any((piece) {
                  if (piece.first != end && piece.last != end) return false;
                  for (int j = 1; j < piece.length; j++) {
                    final p = piece[j - 1], q = piece[j];
                    if ((p.dy - y) * (q.dy - y) > 0 || p.dy == q.dy) continue;
                    final x = p.dx + (q.dx - p.dx) * (y - p.dy) / (q.dy - p.dy);
                    if (x > left - 2 && x < right + 2) return true;
                  }
                  return false;
                });
            return (
              codes: codes,
              lines: lines,
              left: left,
              right: right,
              y: y,
              ends: [
                for (int k = 0; k < run.length; k++)
                  for (final p in points[run[k]])
                    if (!reaches(p, k)) (line: lines[k], point: p),
              ],
            );
          }(),
      ];
    }
  }

  static const _lrt = {'SK', 'PG', 'BP'};
  static const _allSides = ['r', 'l', 'b', 't', 'tr', 'tl', 'br', 'bl'];
  static const _maxTextCache = 800;

  final RailNetwork rail;
  final tracks = <Segment, Path>{};
  final _lrtTracks = <({String line, Path path})>[];
  final _mrtTracks = <({String line, Path path})>[];
  final _stationsByLine = <String, Set<Station>>{};
  final _terminiByLine = <String, Set<Station>>{};
  final _stationInfo = <Station, _StationInfo>{};

  /// The island, with its river and bays cut out, in map units.
  late final coast = Path.combine(
    PathOperation.difference,
    _rings(rail.land),
    _rings(rail.water),
  );

  static Path _rings(List<List<Offset>> rings) {
    final path = Path();
    for (final ring in rings) {
      path.addPolygon(ring, true);
    }
    return path;
  }

  /// The sea around the island: a cool tint of the map's background, as on the printed map.
  /// Without a coastline, the map is all land.
  Color sea(ColorScheme scheme) => rail.land.isEmpty
      ? scheme.surfaceContainerLowest
      : Color.lerp(
          scheme.surfaceContainerLowest,
          scheme.brightness == Brightness.dark ? const Color(0xFF1E2C35) : const Color(0xFFD3E5EE),
          .8,
        )!;

  /// Where each line's track ends at a station, in map units.
  final ends = <Station, Map<String, List<Offset>>>{};

  /// Each station's markers in map units: one level pill per run of lines that meet together,
  /// spanning [left] to [right] at height [y], and the track [ends] it gathers.
  final markers = <Station, List<_MarkerRun>>{};

  static const _cell = 4.0;
  late final Float64List _ax, _ay, _dx, _dy, _len, _lenSq;
  late final List<String> _edgeLine;
  late final Int32List _seenStamp;
  late final int _gridOriginX, _gridOriginY, _gridCols, _gridRows;
  late final Int32List _gridStart, _gridData;
  int _stamp = 0;

  /// Reusable spatial indices and priority buckets for per-frame label placement.
  final _occupied = _RectIndex();
  final _dim = _RectIndex();
  final _tier0 = <Station>[];
  final _tier1 = <Station>[];
  final _tier2 = <Station>[];
  final _tier3 = <Station>[];

  Path _trackOf(Segment seg) =>
      tracks.putIfAbsent(seg, () => Path()..addPolygon(rail.geometry[seg]!, false));

  /// Screen rects of the station markers and names painted in the last frame.
  final marks = <Station, Rect>{};
  final labels = <Station, Rect>{};

  // Cached line colours lifted for dark mode, invalidated only on brightness change.
  Brightness? _paletteBrightness;
  final _baseColors = <String, Color>{};

  // Cached TextPainters (LRU), styles, and layout metrics (scheme-independent).
  int _textSurfaceArgb = 0;
  int _textOnSurfaceArgb = 0;
  Paint? _haloPaint;
  final _textCache = <_TextKey, TextPainter>{};
  final _styleCache = <(double, bool, bool, bool), TextStyle>{};
  final _metricsCache = <(Station, double, bool), _LabelMetrics>{};

  // Cached status-bar fade paint.
  double _fadeWidth = -1, _fadeHeight = -1;
  Paint? _fadePaint;

  void dispose() {
    for (final painter in _textCache.values) {
      painter.dispose();
    }
    _textCache.clear();
    _styleCache.clear();
    _metricsCache.clear();
  }

  void _ensurePalette(Brightness brightness) {
    if (_paletteBrightness == brightness) return;
    _paletteBrightness = brightness;
    _baseColors.clear();
    final dark = brightness == Brightness.dark;
    for (final e in rail.colors.entries) {
      var color = e.value;
      // Deep print colours lighten a little on dark maps without turning neon.
      if (dark && color.computeLuminance() < .25) {
        color = Color.lerp(color, const Color(0xFFFFFFFF), .22)!;
      }
      _baseColors[e.key] = color;
    }
  }

  void _ensureTextTheme(ColorScheme scheme) {
    final surface = scheme.surfaceContainerLowest.toARGB32();
    final onSurface = scheme.onSurface.toARGB32();
    if (_textSurfaceArgb == surface && _textOnSurfaceArgb == onSurface && _haloPaint != null) {
      return;
    }
    for (final painter in _textCache.values) {
      painter.dispose();
    }
    _textCache.clear();
    _styleCache.clear();
    _textSurfaceArgb = surface;
    _textOnSurfaceArgb = onSurface;
    _haloPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..strokeJoin = StrokeJoin.round
      ..color = scheme.surfaceContainerLowest;
  }

  TextPainter _buildText(
    Station s,
    double size,
    bool emphasised,
    bool muted,
    TextAlign align,
    bool halo,
    ColorScheme scheme,
  ) {
    final style = _styleCache.putIfAbsent((size, emphasised, muted, halo), () {
      final base = AppTypography.labelSmall.copyWith(
        fontFamily: 'DMSans',
        fontSize: size,
        height: 1.1,
        letterSpacing: -.1,
        fontWeight: emphasised ? FontWeight.w700 : FontWeight.w600,
      );
      return halo
          ? base.copyWith(foreground: _haloPaint)
          : base.copyWith(color: scheme.onSurface.withValues(alpha: muted ? .45 : .92));
    });
    return TextPainter(
      text: TextSpan(text: s.label?.text ?? s.name, style: style),
      textDirection: TextDirection.ltr,
      textAlign: align,
      maxLines: s.label == null ? 2 : null,
    )..layout(maxWidth: s.label == null ? 96 : double.infinity);
  }

  _LabelMetrics _labelMetrics(
    Station s,
    double size,
    bool emphasised,
    bool muted,
    ColorScheme scheme,
  ) {
    final key = (s, size, emphasised);
    final cached = _metricsCache[key];
    if (cached != null) return cached;
    final textKey = (s, size, emphasised, muted, TextAlign.left, false);
    final existing = _textCache[textKey];
    final tp = existing ?? _buildText(s, size, emphasised, muted, TextAlign.left, false, scheme);
    if (existing == null) _textCache[textKey] = tp;
    final singleLine = s.label != null
        ? !s.label!.text.contains('\n')
        : tp.computeLineMetrics().length <= 1;
    final metrics = (width: tp.width, height: tp.height, singleLine: singleLine);
    _metricsCache[key] = metrics;
    return metrics;
  }

  TextPainter _getText(
    Station s,
    double size,
    bool emphasised,
    bool muted,
    TextAlign align,
    bool halo,
    ColorScheme scheme,
  ) {
    final key = (s, size, emphasised, muted, align, halo);
    final existing = _textCache.remove(key);
    if (existing != null) {
      _textCache[key] = existing;
      return existing;
    }
    final built = _buildText(s, size, emphasised, muted, align, halo, scheme);
    _textCache[key] = built;
    return built;
  }

  void _trimTextCache() {
    while (_textCache.length > _maxTextCache) {
      final oldestKey = _textCache.keys.first;
      _textCache.remove(oldestKey)!.dispose();
    }
  }

  Paint _getFadePaint(double width, double height) {
    if (_fadePaint != null && _fadeWidth == width && _fadeHeight == height) {
      return _fadePaint!;
    }
    _fadeWidth = width;
    _fadeHeight = height;
    return _fadePaint = Paint()
      ..blendMode = BlendMode.dstOut
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        stops: [0, .6, 1],
        colors: [Color(0xFF000000), Color(0xE6000000), Color(0x00000000)],
      ).createShader(Rect.fromLTWH(0, 0, width, height));
  }

  int _nextStamp() {
    _stamp++;
    if (_stamp == 0x7FFFFFFF) {
      _seenStamp.fillRange(0, _seenStamp.length, 0);
      _stamp = 1;
    }
    return _stamp;
  }

  Offset screen(Offset p, RailView view, Size size) =>
      (p - view.center) * view.zoom + size.center(Offset.zero);

  Offset map(Offset p, RailView view, Size size) =>
      (p - size.center(Offset.zero)) / view.zoom + view.center;

  /// How much track runs through [rect], in map units.
  double crossings(Rect rect) {
    if (_gridCols == 0) return 0;
    final x0 = ((rect.left / _cell).floor() - _gridOriginX).clamp(0, _gridCols - 1);
    final x1 = ((rect.right / _cell).floor() - _gridOriginX).clamp(0, _gridCols - 1);
    final y0 = ((rect.top / _cell).floor() - _gridOriginY).clamp(0, _gridRows - 1);
    final y1 = ((rect.bottom / _cell).floor() - _gridOriginY).clamp(0, _gridRows - 1);
    if (rect.right / _cell < _gridOriginX ||
        rect.left / _cell > _gridOriginX + _gridCols ||
        rect.bottom / _cell < _gridOriginY ||
        rect.top / _cell > _gridOriginY + _gridRows) {
      return 0;
    }
    final left = rect.left, right = rect.right, top = rect.top, bottom = rect.bottom;
    final stamp = _nextStamp();
    double length = 0;
    for (int y = y0; y <= y1; y++) {
      final row = y * _gridCols;
      for (int x = x0; x <= x1; x++) {
        final c = row + x;
        final start = _gridStart[c];
        final end = _gridStart[c + 1];
        for (int i = start; i < end; i++) {
          final idx = _gridData[i];
          if (_seenStamp[idx] == stamp) continue;
          _seenStamp[idx] = stamp;
          // Liang–Barsky clipping inlined to avoid allocations and sqrt.
          final ax = _ax[idx], ay = _ay[idx], dx = _dx[idx], dy = _dy[idx];
          double t0 = 0, t1 = 1;
          // Left: -dx * t <= ax - left
          if (dx == 0) {
            if (ax < left || ax > right) continue;
          } else {
            final inv = 1 / dx;
            double a = (left - ax) * inv;
            double b = (right - ax) * inv;
            if (dx < 0) {
              final tmp = a;
              a = b;
              b = tmp;
            }
            if (a > t0) t0 = a;
            if (b < t1) t1 = b;
            if (t0 > t1) continue;
          }
          if (dy == 0) {
            if (ay < top || ay > bottom) continue;
          } else {
            final inv = 1 / dy;
            double a = (top - ay) * inv;
            double b = (bottom - ay) * inv;
            if (dy < 0) {
              final tmp = a;
              a = b;
              b = tmp;
            }
            if (a > t0) t0 = a;
            if (b < t1) t1 = b;
            if (t0 > t1) continue;
          }
          length += (t1 - t0) * _len[idx];
        }
      }
    }
    return length;
  }

  /// The station under [tap]: the nearest marker or name within reach, otherwise the nearest
  /// station.
  Station? stationAt(Offset tap, RailView view, Size size) {
    Station? hit;
    double nearest = double.infinity;
    for (final targets in [marks, labels]) {
      final pad = targets == marks ? 10.0 : 2.0;
      for (final e in targets.entries) {
        final r = e.value;
        if (tap.dx < r.left - pad ||
            tap.dx >= r.right + pad ||
            tap.dy < r.top - pad ||
            tap.dy >= r.bottom + pad) {
          continue;
        }
        final d = (r.center - tap).distanceSquared;
        // Later entries were painted on top, so they win ties.
        if (d <= nearest) {
          nearest = d;
          hit = e.key;
        }
      }
      if (hit != null) return hit;
    }
    Station? best;
    double distanceSq = 24 * 24;
    final cx = view.center.dx, cy = view.center.dy, z = view.zoom;
    final hw = size.width / 2, hh = size.height / 2;
    for (final s in rail.stations.values) {
      final sx = (s.point.dx - cx) * z + hw;
      final sy = (s.point.dy - cy) * z + hh;
      final dx = tap.dx - sx, dy = tap.dy - sy;
      final dSq = dx * dx + dy * dy;
      if (dSq < distanceSq) {
        distanceSq = dSq;
        best = s;
      }
    }
    return best;
  }

  String? lineAt(Offset tap, RailView view, Size size) {
    if (_gridCols == 0) return null;
    final point = map(tap, view, size);
    final px = point.dx, py = point.dy;
    final maxDist = 14 / view.zoom;
    double bestSq = maxDist * maxDist;
    int bestIdx = -1;
    String? line;
    final x0 = (((px - maxDist) / _cell).floor() - _gridOriginX).clamp(0, _gridCols - 1);
    final x1 = (((px + maxDist) / _cell).floor() - _gridOriginX).clamp(0, _gridCols - 1);
    final y0 = (((py - maxDist) / _cell).floor() - _gridOriginY).clamp(0, _gridRows - 1);
    final y1 = (((py + maxDist) / _cell).floor() - _gridOriginY).clamp(0, _gridRows - 1);
    final stamp = _nextStamp();
    for (int y = y0; y <= y1; y++) {
      final row = y * _gridCols;
      for (int x = x0; x <= x1; x++) {
        final c = row + x;
        final start = _gridStart[c];
        final end = _gridStart[c + 1];
        for (int i = start; i < end; i++) {
          final idx = _gridData[i];
          if (_seenStamp[idx] == stamp) continue;
          _seenStamp[idx] = stamp;
          final vx = _dx[idx], vy = _dy[idx];
          final ux = px - _ax[idx], uy = py - _ay[idx];
          final lenSq = _lenSq[idx];
          final t = lenSq == 0 ? 0.0 : ((ux * vx + uy * vy) / lenSq).clamp(0.0, 1.0);
          final rx = ux - vx * t, ry = uy - vy * t;
          final dSq = rx * rx + ry * ry;
          if (dSq < bestSq || (dSq == bestSq && bestIdx != -1 && idx < bestIdx)) {
            bestSq = dSq;
            bestIdx = idx;
            line = _edgeLine[idx];
          }
        }
      }
    }
    return line;
  }
}

/// Reusable coarse screen-space grid for O(1) label/marker overlap checks per frame.
class _RectIndex {
  static const _cell = 64.0;
  static const _pad = 256.0;

  Float64List _l = Float64List(512);
  Float64List _t = Float64List(512);
  Float64List _r = Float64List(512);
  Float64List _b = Float64List(512);
  int _count = 0;

  int _cols = 0, _rows = 0;
  List<List<int>> _cells = const [];
  Int32List _cellStamp = Int32List(0);
  int _stamp = 0;

  void reset(Size size) {
    _count = 0;
    final cols = ((size.width + _pad * 2) / _cell).ceil().clamp(1, 128);
    final rows = ((size.height + _pad * 2) / _cell).ceil().clamp(1, 128);
    if (cols != _cols || rows != _rows) {
      _cols = cols;
      _rows = rows;
      _cells = List<List<int>>.generate(cols * rows, (_) => <int>[], growable: false);
      _cellStamp = Int32List(cols * rows);
      _stamp = 0;
    }
    _stamp++;
    if (_stamp == 0x7FFFFFFF) {
      _cellStamp.fillRange(0, _cellStamp.length, 0);
      _stamp = 1;
    }
  }

  void add(Rect rect) {
    if (_count == _l.length) {
      final next = _l.length * 2;
      _l = Float64List(next)..setRange(0, _count, _l);
      _t = Float64List(next)..setRange(0, _count, _t);
      _r = Float64List(next)..setRange(0, _count, _r);
      _b = Float64List(next)..setRange(0, _count, _b);
    }
    final idx = _count++;
    final l = rect.left, t = rect.top, r = rect.right, b = rect.bottom;
    _l[idx] = l;
    _t[idx] = t;
    _r[idx] = r;
    _b[idx] = b;
    final x0 = ((l + _pad) / _cell).floor().clamp(0, _cols - 1);
    final x1 = ((r + _pad) / _cell).floor().clamp(0, _cols - 1);
    final y0 = ((t + _pad) / _cell).floor().clamp(0, _rows - 1);
    final y1 = ((b + _pad) / _cell).floor().clamp(0, _rows - 1);
    for (int y = y0; y <= y1; y++) {
      final row = y * _cols;
      for (int x = x0; x <= x1; x++) {
        final c = row + x;
        if (_cellStamp[c] != _stamp) {
          _cellStamp[c] = _stamp;
          _cells[c].clear();
        }
        _cells[c].add(idx);
      }
    }
  }

  bool overlapsOther(Rect box, Rect own) {
    final bl = box.left, bt = box.top, br = box.right, bb = box.bottom;
    final ol = own.left, ot = own.top, or = own.right, ob = own.bottom;
    final x0 = ((bl + _pad) / _cell).floor().clamp(0, _cols - 1);
    final x1 = ((br + _pad) / _cell).floor().clamp(0, _cols - 1);
    final y0 = ((bt + _pad) / _cell).floor().clamp(0, _rows - 1);
    final y1 = ((bb + _pad) / _cell).floor().clamp(0, _rows - 1);
    for (int y = y0; y <= y1; y++) {
      final row = y * _cols;
      for (int x = x0; x <= x1; x++) {
        final c = row + x;
        if (_cellStamp[c] != _stamp) continue;
        final list = _cells[c];
        for (int i = 0; i < list.length; i++) {
          final idx = list[i];
          final rl = _l[idx], rt = _t[idx], rr = _r[idx], rb = _b[idx];
          if (bl < rr && rl < br && bt < rb && rt < bb) {
            if (rl == ol && rt == ot && rr == or && rb == ob) continue;
            return true;
          }
        }
      }
    }
    return false;
  }
}

/// The rail schematic in the style of LTA's system map: the printed line strokes, stations as
/// ringed dots and interchanges pills in their lines' colours, and names on the side the map prints them.
/// Codes stay off the map; the station sheet shows them.
class DiagramPainter extends CustomPainter {
  DiagramPainter({
    required this.diagram,
    required this.view,
    required this.scheme,
    required this.onStation,
    required this.originColor,
    required this.destinationColor,
    this.selected,
    this.from,
    this.to,
    this.line,
    this.journey,
    this.reveal = 1,
    this.emphasis = 0,
    this.pop = 1,
    this.settling,
    this.nearest,
    this.highlight = 0,
    this.fade = 0,
    this.frame,
    super.repaint,
  });

  final Diagram diagram;
  final RailView view;
  final ColorScheme scheme;
  final ValueChanged<Station> onStation;
  final Color originColor, destinationColor;
  final Station? selected, nearest;

  /// A journey's chosen ends before it can be planned, ringed like the ends of a journey.
  final Station? from, to;
  final String? line;
  final Journey? journey;

  /// Progress of drawing a new journey's route, 0 to 1.
  final double reveal;

  /// How far unrelated lines have faded for a highlighted line or journey, 0 to 1.
  final double emphasis;

  /// The selected station's marker lifting in, 0 to 1.
  final double pop;

  /// The previous selection, settling back onto the map as [pop] lifts the new one.
  final Station? settling;

  /// The nearest-station pulse, 0 to 1.
  final double highlight;

  /// How far down the lines and names fade out under the status bar, in pixels; the island
  /// stays whole.
  final double fade;

  /// Optional live frame reader used with [repaint] so pan/zoom/animations repaint without
  /// rebuilding the widget tree.
  final DiagramFrame Function()? frame;

  DiagramFrame _currentFrame() =>
      frame?.call() ??
      (view: view, reveal: reveal, emphasis: emphasis, pop: pop, highlight: highlight);

  @override
  SemanticsBuilderCallback get semanticsBuilder => (size) {
    final currentView = _currentFrame().view;
    final bounds = Offset.zero & size;
    return [
      for (final s in diagram.rail.stations.values)
        if (bounds.contains(diagram.screen(s.point, currentView, size)))
          CustomPainterSemantics(
            key: ValueKey(s.name),
            rect: Rect.fromCircle(
              center: diagram.marks[s]?.center ?? diagram.screen(s.point, currentView, size),
              radius: 20,
            ).intersect(bounds),
            properties: SemanticsProperties(
              label: '${s.name}, ${s.codes.join(", ")}',
              button: true,
              selected: s == selected,
              textDirection: TextDirection.ltr,
              onTap: () => onStation(s),
            ),
          ),
    ];
  };

  static final _emptyPaint = Paint();
  static const _shadowBlur = MaskFilter.blur(BlurStyle.normal, 3);

  @override
  void paint(Canvas canvas, Size size) {
    final current = _currentFrame();
    final view = current.view;
    final z = view.zoom;
    final paper = scheme.surfaceContainerLowest;
    diagram._ensurePalette(scheme.brightness);
    diagram._ensureTextTheme(scheme);

    // Land in the map's colour on the sea, so faded lines blend into what lies under them.
    canvas.save();
    canvas.translate(size.width / 2, size.height / 2);
    canvas.scale(z);
    canvas.translate(-view.center.dx, -view.center.dy);
    canvas.drawPath(diagram.coast, Paint()..color = paper);
    canvas.restore();

    if (fade > 0) {
      // Record the foreground once, paint below the status-bar fade directly without a
      // full-screen saveLayer, and isolate only the top strip for the dstOut mask.
      final recorder = ui.PictureRecorder();
      final fg = Canvas(recorder, Offset.zero & size);
      _paintForeground(fg, size, current);
      final picture = recorder.endRecording();
      if (fade < size.height) {
        canvas.save();
        canvas.clipRect(Rect.fromLTRB(0, fade, size.width, size.height), doAntiAlias: false);
        canvas.drawPicture(picture);
        canvas.restore();
      }
      final strip = Rect.fromLTWH(0, 0, size.width, math.min(fade, size.height));
      canvas.save();
      canvas.clipRect(strip, doAntiAlias: false);
      canvas.saveLayer(strip, _emptyPaint);
      canvas.drawPicture(picture);
      canvas.drawRect(strip, diagram._getFadePaint(size.width, fade));
      canvas.restore();
      canvas.restore();
      picture.dispose();
    } else {
      _paintForeground(canvas, size, current);
    }

    diagram._trimTextCache();
  }

  void _paintForeground(Canvas canvas, Size size, DiagramFrame current) {
    final rail = diagram.rail;
    final view = current.view;
    final reveal = current.reveal;
    final emphasis = current.emphasis;
    final pop = current.pop;
    final highlight = current.highlight;
    final z = view.zoom;
    final paper = scheme.surfaceContainerLowest;
    final cx = view.center.dx, cy = view.center.dy;
    final hw = size.width / 2, hh = size.height / 2;

    // Stations and names are laid out well past the edges, so names slide off with the map
    // instead of vanishing, and places near the edge don't change while panning.
    final visL = -160.0, visT = -160.0, visR = size.width + 160.0, visB = size.height + 160.0;

    final Set<Station> active;
    final chosen = <Segment>[];
    if (journey != null) {
      active = <Station>{};
      for (final leg in journey!.legs) {
        active.addAll(leg.stops);
        for (int i = 1; i < leg.stops.length; i++) {
          final a = leg.stops[i - 1], b = leg.stops[i];
          final forward = (a: a, b: b, line: leg.line);
          chosen.add(rail.geometry.containsKey(forward) ? forward : (a: b, b: a, line: leg.line));
        }
      }
    } else if (line != null) {
      active = diagram._stationsByLine[line!] ?? const <Station>{};
    } else {
      active = const <Station>{};
    }

    // Dark maps keep faded lines a little stronger, where they sink into the background sooner.
    final muted = 1 - (scheme.brightness == Brightness.dark ? .7 : .8) * emphasis;
    final baseColors = diagram._baseColors;
    final mutedColors = emphasis == 0
        ? baseColors
        : {for (final e in baseColors.entries) e.key: Color.lerp(paper, e.value, muted)!};
    Color colorOf(String l, bool full) => full ? baseColors[l]! : mutedColors[l]!;

    // The printed track is 1.06 units wide, and LRT track under half that.
    final width = (z * 1.06).clamp(2.2, 12.0);
    final lrtWidth = width * .5;
    double lineWidth(String l) => Diagram._lrt.contains(l) ? lrtWidth : width;

    // Lines: LRT under MRT, faded under highlighted, a journey's route on top.
    final stroke = Paint()
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;

    canvas.save();
    canvas.translate(hw, hh);
    canvas.scale(z);
    canvas.translate(-cx, -cy);

    final invZ = 1 / z;
    void drawMerged(List<({String line, Path path})> entries, double w, bool wantFull) {
      stroke.strokeWidth = w * invZ;
      for (final entry in entries) {
        final full = emphasis == 0 || entry.line == line;
        if (full != wantFull) continue;
        stroke.color = colorOf(entry.line, full);
        canvas.drawPath(entry.path, stroke);
      }
    }

    if (emphasis > 0) {
      drawMerged(diagram._lrtTracks, lrtWidth, false);
      drawMerged(diagram._mrtTracks, width, false);
    }
    drawMerged(diagram._lrtTracks, lrtWidth, true);
    drawMerged(diagram._mrtTracks, width, true);

    if (chosen.isNotEmpty) {
      final stops = journey!.stations;
      final scaled = reveal * chosen.length;
      for (int i = 0; i < chosen.length; i++) {
        final progress = (scaled - i).clamp(0.0, 1.0);
        if (progress <= 0) break;
        final edge = chosen[i];
        final path = diagram._trackOf(edge);
        stroke
          ..color = baseColors[edge.line]!
          ..strokeWidth = lineWidth(edge.line) * invZ;
        if (progress >= 1) {
          canvas.drawPath(path, stroke);
        } else {
          final reverse = edge.a != stops[i];
          final m = path.computeMetrics().first;
          canvas.drawPath(
            m.extractPath(
              reverse ? m.length * (1 - progress) : 0,
              reverse ? m.length : m.length * progress,
            ),
            stroke,
          );
        }
      }
    }
    canvas.restore();

    // Station markers: ringed dots on their line and interchanges as level pills in their lines'
    // colours. The selection, a journey's ends and its transfers lift off the map.
    final origin = journey?.legs.first.stops.first ?? from;
    final destination = journey?.legs.last.stops.last ?? to;
    final Set<Station> transfers;
    if (journey != null && journey!.legs.length > 1) {
      transfers = {for (final leg in journey!.legs.skip(1)) leg.stops.first};
    } else {
      transfers = const <Station>{};
    }
    final focus = <Station>{?selected, ?origin, ?destination, ...transfers};
    final ends = <Station>{?selected, ?origin, ?destination};
    // The lines each station is ridden on in the highlighted journey or line; its other lines fade.
    Map<Station, Set<String>>? lit;
    if (journey != null) {
      lit = <Station, Set<String>>{};
      for (final leg in journey!.legs) {
        for (final stop in leg.stops) {
          (lit[stop] ??= {}).add(leg.line);
        }
      }
    } else if (line != null) {
      lit = null; // Handled directly via active & line check below.
    }

    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    final fill = Paint();
    diagram.marks.clear();
    final occupied = diagram._occupied..reset(size);
    final dim = diagram._dim..reset(size);
    final tier0 = diagram._tier0..clear();
    final tier1 = diagram._tier1..clear();
    final tier2 = diagram._tier2..clear();
    final tier3 = diagram._tier3..clear();
    final fullInk = Color.lerp(paper, scheme.onSurface, .9)!;
    final mutedInk = Color.lerp(paper, scheme.onSurface, muted * .9)!;
    final clampedPop = pop.clamp(0.0, 1.0);

    void drawStation(Station s) {
      final px = (s.point.dx - cx) * z + hw;
      final py = (s.point.dy - cy) * z + hh;
      if (px < visL || px >= visR || py < visT || py >= visB) return;

      final info = diagram._stationInfo[s]!;
      final emphasised = focus.contains(s);
      final isActive = emphasised || active.contains(s);
      final fullAlpha = isActive || emphasis == 0;
      bool lineFull(String l) {
        if (emphasis == 0) return true;
        if (lit != null) {
          final set = lit[s];
          return set == null ? emphasised : (set.isEmpty || set.contains(l));
        }
        if (line != null && active.contains(s)) return l == line;
        return emphasised;
      }

      final interchange = info.interchange;
      final first = info.firstLine;
      final base = interchange
          ? math.max(width * 2.6, 7.5)
          : math.max(lineWidth(first) * (info.isLrt ? 2.6 : 2.1), info.isLrt ? 4.5 : 6.0);
      // The selection and a journey's ends lift: the same marker, larger, on a white rim with a
      // shadow; ends also wear their colour around the rim, and transfers lift a little. The
      // selection grows in with [pop].
      final lift = ends.contains(s)
          ? (s == selected && s != origin && s != destination ? clampedPop : 1.0)
          : transfers.contains(s)
          ? .4
          : s == settling
          ? 1 - clampedPop
          : 0.0;
      final end = s == origin
          ? originColor
          : s == destination
          ? destinationColor
          : null;
      final d = base + (math.max(base * 1.35, interchange ? 12.0 : 11.0) - base) * lift;
      // The rim sets each pill off the track under it, in proportion to the pill.
      final rim = (d * .15).clamp(2.0, 3.5) + lift;
      final ink = fullAlpha ? fullInk : mutedInk;
      final rimColor = lift == 0 ? paper : Color.lerp(paper, const Color(0xFFFFFFFF), lift)!;
      final outer = rim + (end != null ? 3 : 0);
      final pad = d / 2 + outer;

      // Each pill spans where its lines end, at least long enough to give every line its colour.
      final stationRuns = diagram.markers[s]!;
      final runCount = stationRuns.length;
      double bLeft = double.infinity, bTop = double.infinity;
      double bRight = double.negativeInfinity, bBottom = double.negativeInfinity;
      // Most stations have 1 run; compute screen endpoints inline.
      double ax0 = 0, bx0 = 0, ry0 = 0;
      List<(double ax, double bx, double ry)>? multiRuns;
      if (runCount == 1) {
        final run = stationRuns.first;
        final rx = ((run.left + run.right) * .5 - cx) * z + hw;
        ry0 = (run.y - cy) * z + hh;
        final half = math.max((run.right - run.left) * z, (run.codes.length - 1) * d * .7) * .5;
        ax0 = rx - half;
        bx0 = rx + half;
        bLeft = ax0 - pad;
        bTop = ry0 - pad;
        bRight = bx0 + pad;
        bBottom = ry0 + pad;
      } else {
        multiRuns = List.generate(runCount, (i) {
          final run = stationRuns[i];
          final rx = ((run.left + run.right) * .5 - cx) * z + hw;
          final ry = (run.y - cy) * z + hh;
          final half = math.max((run.right - run.left) * z, (run.codes.length - 1) * d * .7) * .5;
          final ax = rx - half, bx = rx + half;
          if (ax - pad < bLeft) bLeft = ax - pad;
          if (ry - pad < bTop) bTop = ry - pad;
          if (bx + pad > bRight) bRight = bx + pad;
          if (ry + pad > bBottom) bBottom = ry + pad;
          return (ax, bx, ry);
        }, growable: false);
      }
      final bounds = Rect.fromLTRB(bLeft, bTop, bRight, bBottom);

      if (s == nearest && highlight > 0 && highlight < 1) {
        canvas.drawCircle(
          bounds.center,
          bounds.longestSide / 2 + 4 + highlight * 14,
          paint
            ..strokeWidth = 3
            ..color = scheme.primary.withValues(alpha: 1 - highlight),
        );
      }

      // Track that stops short of the level pill (loops, branches, steep lines) runs into it.
      for (int r = 0; r < runCount; r++) {
        final run = stationRuns[r];
        if (run.ends.isEmpty) continue;
        final ax = runCount == 1 ? ax0 : multiRuns![r].$1;
        final bx = runCount == 1 ? bx0 : multiRuns![r].$2;
        final ry = runCount == 1 ? ry0 : multiRuns![r].$3;
        for (final e in run.ends) {
          final fx = (e.point.dx - cx) * z + hw;
          final fy = (e.point.dy - cy) * z + hh;
          final tx = fx.clamp(ax, bx);
          final ddx = tx - fx, ddy = ry - fy;
          if (ddx * ddx + ddy * ddy < 1) continue;
          canvas.drawLine(
            Offset(fx, fy),
            Offset(tx, ry),
            paint
              ..strokeWidth = lineWidth(e.line)
              ..color = colorOf(e.line, lineFull(e.line)),
          );
        }
      }

      // A tap-out transfer's markers are joined by a dashed walk, as printed.
      if (multiRuns != null) {
        for (int i = 1; i < runCount; i++) {
          final prev = multiRuns[i - 1], curr = multiRuns[i];
          final a = Offset((prev.$1 + prev.$2) * .5, prev.$3);
          final b = Offset((curr.$1 + curr.$2) * .5, curr.$3);
          final length = (b - a).distance;
          if (length < 1) continue;
          final w = math.max(1.6, base * .24);
          canvas.drawLine(
            a,
            b,
            paint
              ..strokeWidth = w + 2
              ..strokeCap = StrokeCap.round
              ..color = paper,
          );
          paint
            ..strokeWidth = w
            ..strokeCap = StrokeCap.butt
            ..color = ink;
          final dash = w * 1.6, step = dash + w * 2, axis = (b - a) / length;
          for (double t = 0; t < length; t += step) {
            canvas.drawLine(a + axis * t, a + axis * math.min(t + dash, length), paint);
          }
          paint.strokeCap = StrokeCap.round;
        }
      }

      final radius = Radius.circular(d * .5);
      for (int r = 0; r < runCount; r++) {
        final run = stationRuns[r];
        final ax = runCount == 1 ? ax0 : multiRuns![r].$1;
        final bx = runCount == 1 ? bx0 : multiRuns![r].$2;
        final ry = runCount == 1 ? ry0 : multiRuns![r].$3;
        final length = bx - ax + d;
        final halfD = d * .5;
        final sLeft = (ax + bx - length) * .5;
        final sTop = ry - halfD;
        final sRight = sLeft + length;
        final sBottom = ry + halfD;
        final shape = RRect.fromLTRBR(sLeft, sTop, sRight, sBottom, radius);

        if (lift > 0) {
          canvas.drawRRect(
            shape.inflate(outer).shift(const Offset(0, 1)),
            fill
              ..color = const Color(0xFF000000).withValues(alpha: .3 * lift)
              ..maskFilter = _shadowBlur,
          );
          fill.maskFilter = null;
        }
        if (end != null) {
          canvas.drawRRect(
            shape.inflate(rim + 1.5),
            paint
              ..strokeWidth = 3
              ..color = end,
          );
        }
        if (interchange) {
          // An interchange is a pill in its lines' colours, left to right as printed.
          final n = run.lines.length;
          final part = length / n;
          if (n == 1) {
            final l = run.lines[0];
            canvas.drawRRect(shape, fill..color = colorOf(l, lineFull(l)));
          } else if (part >= halfD) {
            // Each end slice spans past the semicircular cap, so direct RRect/Rect draws match
            // clipRRect without per-interchange stencil passes.
            final l0 = run.lines[0];
            canvas.drawRRect(
              RRect.fromLTRBAndCorners(
                sLeft,
                sTop,
                sLeft + part + .5,
                sBottom,
                topLeft: radius,
                bottomLeft: radius,
              ),
              fill..color = colorOf(l0, lineFull(l0)),
            );
            for (int i = 1; i < n - 1; i++) {
              final l = run.lines[i];
              canvas.drawRect(
                Rect.fromLTWH(sLeft + part * i, sTop, part + .5, d),
                fill..color = colorOf(l, lineFull(l)),
              );
            }
            final ln = run.lines[n - 1];
            canvas.drawRRect(
              RRect.fromLTRBAndCorners(
                sLeft + part * (n - 1),
                sTop,
                sRight,
                sBottom,
                topRight: radius,
                bottomRight: radius,
              ),
              fill..color = colorOf(ln, lineFull(ln)),
            );
          } else {
            canvas.save();
            canvas.clipRRect(shape);
            for (int i = 0; i < n; i++) {
              final l = run.lines[i];
              canvas.drawRect(
                Rect.fromLTWH(sLeft + part * i, sTop, part + .5, d),
                fill..color = colorOf(l, lineFull(l)),
              );
            }
            canvas.restore();
          }
          if (n > 1) {
            paint
              ..strokeWidth = math.max(1.5, rim * .6)
              ..color = rimColor;
            for (int i = 1; i < n; i++) {
              final x = sLeft + part * i;
              canvas.drawLine(Offset(x, sTop), Offset(x, sBottom), paint);
            }
          }
        } else {
          // A stop is a ringed dot on its line, filling with the line's colour as it lifts.
          canvas.drawRRect(shape, fill..color = colorOf(first, fullAlpha));
          final hole = (halfD - math.max(1.2, d * .25)) * (1 - lift);
          if (hole > 0) {
            canvas.drawCircle(Offset((sLeft + sRight) * .5, ry), hole, fill..color = paper);
          }
        }
        if (interchange || lift > 0) {
          canvas.drawRRect(
            shape.inflate(rim / 2 - .5),
            paint
              ..strokeWidth = rim
              ..color = rimColor,
          );
        }
      }

      diagram.marks[s] = bounds;
      // Faded stations don't push the names of a highlighted journey or line aside, only other
      // faded names.
      (fullAlpha ? occupied : dim).add(bounds.inflate(1));
      if (emphasised) {
        tier0.add(s);
      } else if (isActive) {
        tier1.add(s);
      } else if (interchange) {
        tier2.add(s);
      } else {
        tier3.add(s);
      }
    }

    // Draw background stations first, then settling, transfers, and journey/selected ends on top.
    for (final s in rail.stations.values) {
      if (!focus.contains(s) && s != settling) drawStation(s);
    }
    if (settling case final s? when !focus.contains(s)) drawStation(s);
    for (final s in transfers) {
      if (!ends.contains(s)) drawStation(s);
    }
    for (final s in ends) {
      drawStation(s);
    }

    // Names, emphasised and interchange stations first so they win collisions.
    diagram.labels.clear();
    final gap = (2 + z * .5).clamp(3.0, 6.0);
    // Names scale with the map as printed (3 units for MRT, 2.2 for LRT), within readable bounds,
    // in half-pixel steps so cached layouts are reused.
    final mrtFontSize = ((z * 2.75).clamp(10.5, 17.0) * 2).round() * .5;
    final lrtFontSize = ((z * 2.0).clamp(9.5, 13.0) * 2).round() * .5;
    final termini = line == null ? const <Station>{} : (diagram._terminiByLine[line!] ?? const {});
    final screenL = 4.0, screenT = 4.0, screenR = size.width - 4.0, screenB = size.height - 4.0;
    final halfTrackMap = width * .5 * invZ;

    void placeLabel(Station s, bool emphasised, bool isActive) {
      final info = diagram._stationInfo[s]!;
      final tier = emphasised || info.interchange
          ? 0
          : info.isLrt
          ? 2
          : 1;
      final isTerminus = termini.isNotEmpty && termini.contains(s);
      if (!emphasised && !isTerminus && z < const [1.2, 2.9, 4.2][tier]) return;
      final m = diagram.marks[s]!;
      final faded = !emphasised && !isActive && emphasis > .5;
      final fontSize = tier == 2 ? lrtFontSize : mrtFontSize;
      final metrics = diagram._labelMetrics(s, fontSize, emphasised, faded, scheme);
      final w = metrics.width, h = metrics.height;

      // The free place with the least track through it wins, leaning towards the printed side;
      // a place clear of track ends the search. Emphasised names also stay on screen; others keep
      // their side while panning.
      Rect? bestBox;
      TextAlign bestAlign = TextAlign.left;
      double least = double.infinity;
      // Corner names may cut the empty corner of their own marker's bounds.
      final own = m.inflate(1);
      int candIdx = 0;

      bool tryCandidate(Rect box, TextAlign align) {
        final i = candIdx++;
        if (occupied.overlapsOther(box, own) || (faded && dim.overlapsOther(box, own))) {
          return false;
        }
        final inside =
            !emphasised ||
            (box.left >= screenL &&
                box.top >= screenT &&
                box.right < screenR &&
                box.bottom < screenB);
        // Track through the name, in screen pixels.
        final ml = (box.left + 1.5 - hw) * invZ + cx - halfTrackMap;
        final mt = (box.top + 1.5 - hh) * invZ + cy - halfTrackMap;
        final mr = (box.right - 1.5 - hw) * invZ + cx + halfTrackMap;
        final mb = (box.bottom - 1.5 - hh) * invZ + cy + halfTrackMap;
        final crossed = diagram.crossings(Rect.fromLTRB(ml, mt, mr, mb)) * z;
        final score = crossed + i * .7 + (inside ? 0 : 1e4);
        if (score < least) {
          least = score;
          bestBox = box;
          bestAlign = align;
          if (crossed == 0 && inside) return true;
        }
        return false;
      }

      var done = false;
      final printed = _printed(s, m, w, h, gap, z);
      if (printed != null) {
        done = tryCandidate(printed.box, printed.align);
      }
      if (!done) {
        for (final side in info.sides) {
          final cand = _beside(side, m, w, h, gap);
          if (tryCandidate(cand.box, cand.align)) break;
        }
      }

      // A minor name with nowhere clear waits for a closer zoom rather than striking through
      // track; interchanges, the names riders navigate by, tolerate a little more.
      if (bestBox == null || !emphasised && !isTerminus && least > (info.interchange ? 24 : 10)) {
        return;
      }
      final box = bestBox!;
      diagram.labels[s] = box;
      // Names keep a little apart so neighbours don't read as one.
      occupied.add(box.inflate(2));
      // Names of stations past the edge fade as they go, rather than vanishing at once.
      final c = m.center;
      final out = math.max(
        math.max(-c.dx, c.dx - size.width),
        math.max(-c.dy, c.dy - size.height),
      );
      final edgeFade = 1 - (out / 48).clamp(0.0, 1.0);
      if (edgeFade <= 0) return;

      final align = metrics.singleLine ? TextAlign.left : bestAlign;
      final halo = diagram._getText(s, fontSize, emphasised, faded, align, true, scheme);
      final name = diagram._getText(s, fontSize, emphasised, faded, align, false, scheme);
      if (edgeFade < 1) {
        canvas.saveLayer(
          box.inflate(3),
          Paint()..color = const Color(0xFF000000).withValues(alpha: edgeFade),
        );
      }
      halo.paint(canvas, box.topLeft);
      name.paint(canvas, box.topLeft);
      if (edgeFade < 1) canvas.restore();
    }

    for (final s in tier0) {
      placeLabel(s, true, true);
    }
    for (final s in tier1) {
      placeLabel(s, false, true);
    }
    for (final s in tier2) {
      placeLabel(s, false, false);
    }
    for (final s in tier3) {
      placeLabel(s, false, false);
    }
  }

  /// A [w] by [h] name on [side] of the marker [m], aligned towards it.
  ({Rect box, TextAlign align}) _beside(String side, Rect m, double w, double h, double gap) {
    final c = m.center;
    // Corner names sit a little in from the marker's corner, so they still read as its name.
    final inset = gap * .2;
    return switch (side) {
      'l' => (box: Rect.fromLTWH(m.left - gap - w, c.dy - h / 2, w, h), align: TextAlign.right),
      't' => (box: Rect.fromLTWH(c.dx - w / 2, m.top - gap - h, w, h), align: TextAlign.center),
      'b' => (box: Rect.fromLTWH(c.dx - w / 2, m.bottom + gap, w, h), align: TextAlign.center),
      'tr' => (box: Rect.fromLTWH(m.right + inset, m.top - h + inset, w, h), align: TextAlign.left),
      'tl' => (
        box: Rect.fromLTWH(m.left - inset - w, m.top - h + inset, w, h),
        align: TextAlign.right,
      ),
      'br' => (box: Rect.fromLTWH(m.right + inset, m.bottom - inset, w, h), align: TextAlign.left),
      'bl' => (
        box: Rect.fromLTWH(m.left - inset - w, m.bottom - inset, w, h),
        align: TextAlign.right,
      ),
      _ => (box: Rect.fromLTWH(m.right + gap, c.dy - h / 2, w, h), align: TextAlign.left),
    };
  }

  /// [s]'s name where the official map prints it: on the same side of the station and aligned the
  /// same way, but held against the marker [m] so it never drifts from it.
  ({Rect box, TextAlign align})? _printed(
    Station s,
    Rect m,
    double w,
    double h,
    double gap,
    double z,
  ) {
    final label = s.label;
    if (label == null) return null;
    final c = m.center;
    final b = label.box;
    if (b.left > 0 || b.right < 0) {
      // Beside the marker, raised or lowered as printed while still level with it.
      final y = (c.dy + b.center.dy * z).clamp(m.top - h / 2 + 2, m.bottom + h / 2 - 2) - h / 2;
      return b.left > 0
          ? (box: Rect.fromLTWH(m.right + gap, y, w, h), align: TextAlign.left)
          : (box: Rect.fromLTWH(m.left - gap - w, y, w, h), align: TextAlign.right);
    }
    // Above or below, hanging from the printed edge but never clear of the marker.
    final (left, align) = switch (label.align) {
      'l' => (c.dx + b.left * z, TextAlign.left),
      'r' => (c.dx + b.right * z - w, TextAlign.right),
      _ => (c.dx + b.center.dx * z - w / 2, TextAlign.center),
    };
    final x = left.clamp(m.left - w, m.right);
    return b.center.dy > 0
        ? (box: Rect.fromLTWH(x, m.bottom + gap, w, h), align: align)
        : (box: Rect.fromLTWH(x, m.top - gap - h, w, h), align: align);
  }

  @override
  bool shouldRepaint(DiagramPainter old) =>
      old.diagram != diagram ||
      old.view != view ||
      old.scheme != scheme ||
      old.originColor != originColor ||
      old.destinationColor != destinationColor ||
      old.selected != selected ||
      old.from != from ||
      old.to != to ||
      old.line != line ||
      old.journey != journey ||
      old.reveal != reveal ||
      old.emphasis != emphasis ||
      old.pop != pop ||
      old.settling != settling ||
      old.nearest != nearest ||
      old.highlight != highlight ||
      old.fade != fade;

  @override
  bool shouldRebuildSemantics(DiagramPainter oldDelegate) =>
      oldDelegate.view != view ||
      oldDelegate.selected != selected ||
      oldDelegate.diagram != diagram;
}
