import 'dart:math' as math;
import 'package:flutter/semantics.dart' show SemanticsProperties;
import 'package:material_ui/material_ui.dart';
import 'package:transito/models/app/app_typography.dart';
import 'network.dart';

typedef RailView = ({Offset center, double zoom});

/// Cached geometry and text for painting the schematic, plus hit targets from the last frame.
class Diagram {
  Diagram(this.rail) {
    for (final e in rail.geometry.entries) {
      tracks[e.key] = Path()..addPolygon(e.value, false);
      ((ends[e.key.a] ??= {})[e.key.line] ??= []).add(e.value.first);
      ((ends[e.key.b] ??= {})[e.key.line] ??= []).add(e.value.last);
      for (int i = 1; i < e.value.length; i++) {
        final a = e.value[i - 1], b = e.value[i];
        final box = Rect.fromPoints(a, b);
        for (int x = (box.left / _cell).floor(); x <= (box.right / _cell).floor(); x++) {
          for (int y = (box.top / _cell).floor(); y <= (box.bottom / _cell).floor(); y++) {
            (_grid[(x, y)] ??= []).add((a, b));
          }
        }
      }
    }
    for (final s in rail.stations.values) {
      // Each line meets the station where its track was cut, at one end or several (a loop or
      // branch); codes without track sit on their badge.
      final points = [
        for (final c in s.codes) ends[s]?[RailNetwork.lineOf(c)] ?? [s.badge(c)],
      ];
      Offset mean(List<Offset> p) => p.reduce((a, b) => a + b) / p.length.toDouble();
      final runs = [
        [0],
      ];
      for (int i = 1; i < points.length; i++) {
        // As printed, only a transfer that means tapping out splits into a marker per side.
        if (s.walk != null && (mean(points[i]) - mean(points[runs.last.last])).distance > 7) {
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
            final lines = [for (final c in codes) RailNetwork.lineOf(c)];
            final heights = [for (final i in run) mean(points[i]).dy]..sort();
            final middle = heights.length.isOdd
                ? heights[heights.length ~/ 2]
                : (heights[heights.length ~/ 2 - 1] + heights[heights.length ~/ 2]) / 2;
            final tracks = [
              for (final l in lines)
                [
                  for (final e in rail.geometry.entries)
                    if (e.key.line == l && (e.key.a == s || e.key.b == s)) e.value,
                ],
            ];
            // Where each line is at height [y]: on its track if it reaches it, otherwise its
            // nearest end, with how far off that end is.
            (double, double) at(int k, double y) {
              final end = mean(points[run[k]]);
              double? x;
              for (final piece in tracks[k]) {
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
                final found = [for (int k = 0; k < run.length; k++) at(k, t)];
                final xs = [for (final f in found) f.$1];
                final cost =
                    xs.reduce(math.max) -
                    xs.reduce(math.min) +
                    found.fold(0.0, (sum, f) => sum + f.$2 * 3) +
                    (t - middle).abs() * .3;
                if (cost < best) {
                  best = cost;
                  y = t;
                }
              }
            }
            final xs = run.length > 1
                ? [for (int k = 0; k < run.length; k++) at(k, y).$1]
                : [for (final p in points[run.first]) p.dx];
            if (run.length == 1) y = mean(points[run.first]).dy;
            final left = xs.reduce(math.min), right = xs.reduce(math.max);
            // Track that already runs through the pill needs nothing more; an end that stops short
            // of it (a loop, a branch) gets a stub.
            bool reaches(Offset end, int k) =>
                (end.dy - y).abs() < .3 ||
                tracks[k].any((piece) {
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
  final RailNetwork rail;
  final tracks = <Segment, Path>{};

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
  final markers =
      <
        Station,
        List<
          ({
            List<String> codes,
            double left,
            double right,
            double y,
            List<({String line, Offset point})> ends,
          })
        >
      >{};

  static const _cell = 4.0;
  final _grid = <(int, int), List<(Offset, Offset)>>{};
  final _seen = <(Offset, Offset)>{};

  /// Screen rects of the station markers and names painted in the last frame.
  final marks = <Station, Rect>{};
  final labels = <Station, Rect>{};
  final text = <String, TextPainter>{};

  void dispose() {
    for (final painter in text.values) {
      painter.dispose();
    }
    text.clear();
  }

  Offset screen(Offset p, RailView view, Size size) =>
      (p - view.center) * view.zoom + size.center(Offset.zero);

  Offset map(Offset p, RailView view, Size size) =>
      (p - size.center(Offset.zero)) / view.zoom + view.center;

  /// How much track runs through [rect], in map units.
  double crossings(Rect rect) {
    double length = 0;
    _seen.clear();
    for (int x = (rect.left / _cell).floor(); x <= (rect.right / _cell).floor(); x++) {
      for (int y = (rect.top / _cell).floor(); y <= (rect.bottom / _cell).floor(); y++) {
        for (final edge in _grid[(x, y)] ?? const <(Offset, Offset)>[]) {
          if (_seen.add(edge)) length += _clipped(edge.$1, edge.$2, rect);
        }
      }
    }
    return length;
  }

  /// The length of the line from [a] to [b] inside [r] (Liang–Barsky clipping).
  static double _clipped(Offset a, Offset b, Rect r) {
    double t0 = 0, t1 = 1;
    final dx = b.dx - a.dx, dy = b.dy - a.dy;
    bool clip(double p, double q) {
      if (p == 0) return q >= 0;
      final t = q / p;
      if (p < 0) {
        if (t > t1) return false;
        if (t > t0) t0 = t;
      } else {
        if (t < t0) return false;
        if (t < t1) t1 = t;
      }
      return true;
    }

    if (!clip(-dx, a.dx - r.left) ||
        !clip(dx, r.right - a.dx) ||
        !clip(-dy, a.dy - r.top) ||
        !clip(dy, r.bottom - a.dy)) {
      return 0;
    }
    return (t1 - t0) * math.sqrt(dx * dx + dy * dy);
  }

  /// The station under [tap]: the nearest marker or name within reach, otherwise the nearest
  /// station.
  Station? stationAt(Offset tap, RailView view, Size size) {
    Station? hit;
    double nearest = double.infinity;
    for (final targets in [marks, labels]) {
      for (final e in targets.entries) {
        if (!e.value.inflate(targets == marks ? 10 : 2).contains(tap)) continue;
        final d = (e.value.center - tap).distance;
        // Later entries were painted on top, so they win ties.
        if (d <= nearest) {
          nearest = d;
          hit = e.key;
        }
      }
      if (hit != null) return hit;
    }
    Station? best;
    double distance = 24;
    for (final s in rail.stations.values) {
      final d = (tap - screen(s.point, view, size)).distance;
      if (d < distance) {
        distance = d;
        best = s;
      }
    }
    return best;
  }

  String? lineAt(Offset tap, RailView view, Size size) {
    final point = map(tap, view, size);
    double best = 14 / view.zoom;
    String? line;
    for (final e in rail.geometry.entries) {
      for (int i = 1; i < e.value.length; i++) {
        final start = e.value[i - 1], v = e.value[i] - start, u = point - start;
        final t = ((u.dx * v.dx + u.dy * v.dy) / v.distanceSquared).clamp(0.0, 1.0);
        final d = (u - v * t).distance;
        if (d < best) {
          best = d;
          line = e.key.line;
        }
      }
    }
    return line;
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

  @override
  SemanticsBuilderCallback get semanticsBuilder =>
      (size) => [
        for (final s in diagram.rail.stations.values)
          if ((Offset.zero & size).contains(diagram.screen(s.point, view, size)))
            CustomPainterSemantics(
              key: ValueKey(s.name),
              rect: Rect.fromCircle(
                center: diagram.marks[s]?.center ?? diagram.screen(s.point, view, size),
                radius: 20,
              ).intersect(Offset.zero & size),
              properties: SemanticsProperties(
                label: '${s.name}, ${s.codes.join(", ")}',
                button: true,
                selected: s == selected,
                textDirection: TextDirection.ltr,
                onTap: () => onStation(s),
              ),
            ),
      ];

  static const _lrt = {'SK', 'PG', 'BP'};

  /// [line]'s colour, lifted on dark maps and blended into the map when faded to [alpha].
  ///
  /// Blending instead of transparency keeps crossings and pill joins from showing seams.
  Color _color(String line, [double alpha = 1]) {
    var color = diagram.rail.colors[line]!;
    // Deep print colours lighten a little on dark maps without turning neon.
    if (scheme.brightness == Brightness.dark && color.computeLuminance() < .25) {
      color = Color.lerp(color, const Color(0xFFFFFFFF), .22)!;
    }
    return alpha >= 1 ? color : Color.lerp(scheme.surfaceContainerLowest, color, alpha)!;
  }

  /// A station name at [size], with a halo in the map colour so it reads where it crosses a line.
  /// As on the printed map, every name has one weight; only emphasised stations are bolder.
  (TextPainter, TextPainter) _nameText(
    Station s,
    double size,
    bool emphasised,
    bool muted,
    TextAlign align,
  ) {
    final key =
        'name:${s.name}:$size:$emphasised:$muted:$align:'
        '${scheme.surfaceContainerLowest.toARGB32()}:${scheme.onSurface.toARGB32()}';
    TextPainter build(bool halo) {
      final base = AppTypography.labelSmall.copyWith(
        fontFamily: 'DMSans',
        fontSize: size,
        height: 1.1,
        letterSpacing: -.1,
        fontWeight: emphasised ? FontWeight.w700 : FontWeight.w600,
      );
      return TextPainter(
        text: TextSpan(
          text: s.label?.text ?? s.name,
          style: halo
              ? base.copyWith(
                  foreground: Paint()
                    ..style = PaintingStyle.stroke
                    ..strokeWidth = 3
                    ..strokeJoin = StrokeJoin.round
                    ..color = scheme.surfaceContainerLowest,
                )
              : base.copyWith(color: scheme.onSurface.withValues(alpha: muted ? .45 : .92)),
        ),
        textDirection: TextDirection.ltr,
        textAlign: align,
        maxLines: s.label == null ? 2 : null,
      )..layout(maxWidth: s.label == null ? 96 : double.infinity);
    }

    return (
      diagram.text.putIfAbsent('$key:halo', () => build(true)),
      diagram.text.putIfAbsent(key, () => build(false)),
    );
  }

  bool _isLrt(Station s) => s.codes.every((c) => _lrt.contains(RailNetwork.lineOf(c)));

  @override
  void paint(Canvas canvas, Size size) {
    final rail = diagram.rail;
    final z = view.zoom;
    // Layouts are cached per size and style; start afresh before pinching through many sizes
    // piles them up.
    if (diagram.text.length > 600) diagram.dispose();
    // Stations and names are laid out well past the edges, so names slide off with the map
    // instead of vanishing, and places near the edge don't change while panning.
    final visible = (Offset.zero & size).inflate(160);
    Offset position(Station s) => diagram.screen(s.point, view, size);

    final active = <Station>{};
    final chosen = <Segment>[];
    if (journey != null) {
      for (final leg in journey!.legs) {
        active.addAll(leg.stops);
        for (int i = 1; i < leg.stops.length; i++) {
          final a = leg.stops[i - 1], b = leg.stops[i];
          chosen.add(
            diagram.tracks.containsKey((a: a, b: b, line: leg.line))
                ? (a: a, b: b, line: leg.line)
                : (a: b, b: a, line: leg.line),
          );
        }
      }
    } else if (line != null) {
      for (final s in rail.segments.where((s) => s.line == line)) {
        active.addAll([s.a, s.b]);
      }
    }
    // Dark maps keep faded lines a little stronger, where they sink into the background sooner.
    final muted = 1 - (scheme.brightness == Brightness.dark ? .7 : .8) * emphasis;
    // The printed track is 1.06 units wide, and LRT track under half that.
    final width = (z * 1.06).clamp(2.2, 12.0);
    double lineWidth(String line) => width * (_lrt.contains(line) ? .5 : 1);

    // Lines: LRT under MRT, faded under highlighted, a journey's route on top.
    final stroke = Paint()
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;
    canvas.save();
    canvas.translate(size.width / 2, size.height / 2);
    canvas.scale(z);
    canvas.translate(-view.center.dx, -view.center.dy);
    // Land in the map's colour on the sea, so faded lines blend into what lies under them.
    canvas.drawPath(diagram.coast, Paint()..color = scheme.surfaceContainerLowest);
    canvas.restore();
    if (fade > 0) canvas.saveLayer(Offset.zero & size, Paint());
    canvas.save();
    canvas.translate(size.width / 2, size.height / 2);
    canvas.scale(z);
    canvas.translate(-view.center.dx, -view.center.dy);
    void track(Segment edge, double alpha, {double progress = 1, bool reverse = false}) {
      final path = diagram.tracks[edge]!;
      stroke
        ..color = _color(edge.line, alpha)
        ..strokeWidth = lineWidth(edge.line) / z;
      if (progress >= 1) {
        canvas.drawPath(path, stroke);
      } else if (progress > 0) {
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

    double alphaOf(String l) => emphasis == 0 || l == line ? 1 : muted;
    final layers = rail.segments.toList()
      ..sort((a, b) {
        int rank(Segment e) => (alphaOf(e.line) < 1 ? 0 : 2) + (_lrt.contains(e.line) ? 0 : 1);
        return rank(a).compareTo(rank(b));
      });
    for (final edge in layers) {
      track(edge, alphaOf(edge.line));
    }
    final stops = journey?.stations;
    for (int i = 0; i < chosen.length; i++) {
      track(
        chosen[i],
        1,
        progress: (reveal * chosen.length - i).clamp(0, 1),
        reverse: chosen[i].a != stops![i],
      );
    }
    canvas.restore();

    // Station markers: ringed dots on their line and interchanges as level pills in their lines'
    // colours. The selection, a journey's ends and its transfers lift off the map.
    final origin = journey?.legs.first.stops.first ?? from;
    final destination = journey?.legs.last.stops.last ?? to;
    final transfers = {
      if (journey != null)
        for (final leg in journey!.legs.skip(1)) leg.stops.first,
    };
    final focus = {?selected, ?origin, ?destination, ...transfers};
    final ends = {?selected, ?origin, ?destination};
    // The lines each station is ridden on in the highlighted journey or line; its other lines fade.
    final lit = <Station, Set<String>>{};
    if (journey != null) {
      for (final leg in journey!.legs) {
        for (final stop in leg.stops) {
          (lit[stop] ??= {}).add(leg.line);
        }
      }
    } else if (line != null) {
      for (final s in active) {
        (lit[s] ??= {}).add(line!);
      }
    }
    final order = [
      ...rail.stations.values.where((s) => !focus.contains(s) && s != settling),
      if (settling case final s? when !focus.contains(s)) s,
      ...transfers.where((s) => !ends.contains(s)),
      ...ends,
    ];
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    final fill = Paint();
    diagram.marks.clear();
    final occupied = <Rect>[];
    final dim = <Rect>[];
    final drawn = <Station>[];
    final paper = scheme.surfaceContainerLowest;
    for (final s in order) {
      final p = position(s);
      if (!visible.contains(p)) continue;
      final emphasised = focus.contains(s);
      final alpha = emphasised || active.contains(s) || emphasis == 0 ? 1.0 : muted;
      double alphaAt(String l) =>
          emphasis == 0 || (lit[s]?.contains(l) ?? emphasised) || lit[s]?.isEmpty == true
          ? 1
          : muted;
      final interchange = s.codes.length > 1;
      final first = RailNetwork.lineOf(s.codes.first);
      final base = interchange
          ? math.max(width * 2.6, 7.5)
          : math.max(lineWidth(first) * (_isLrt(s) ? 2.6 : 2.1), _isLrt(s) ? 4.5 : 6.0);
      // The selection and a journey's ends lift: the same marker, larger, on a white rim with a
      // shadow; ends also wear their colour around the rim, and transfers lift a little. The
      // selection grows in with [pop].
      final lift = ends.contains(s)
          ? (s == selected && s != origin && s != destination ? pop.clamp(0.0, 1.0) : 1.0)
          : transfers.contains(s)
          ? .4
          : s == settling
          ? 1 - pop.clamp(0.0, 1.0)
          : 0.0;
      final end = s == origin
          ? originColor
          : s == destination
          ? destinationColor
          : null;
      final d = base + (math.max(base * 1.35, interchange ? 12.0 : 11.0) - base) * lift;
      // The rim sets each pill off the track under it, in proportion to the pill.
      final rim = (d * .15).clamp(2.0, 3.5) + lift.clamp(0.0, 1.0);
      final ink = Color.lerp(paper, scheme.onSurface, alpha * .9)!;
      final rimColor = Color.lerp(paper, const Color(0xFFFFFFFF), lift.clamp(0.0, 1.0))!;
      // Each pill spans where its lines end, at least long enough to give every line its colour.
      final runs = [
        for (final run in diagram.markers[s]!)
          () {
            final c = diagram.screen(Offset((run.left + run.right) / 2, run.y), view, size);
            final half = math.max((run.right - run.left) * z, (run.codes.length - 1) * d * .7) / 2;
            return (
              codes: run.codes,
              a: c - Offset(half, 0),
              b: c + Offset(half, 0),
              ends: run.ends,
            );
          }(),
      ];
      final outer = rim + (end != null ? 3 : 0);
      final bounds = runs
          .map((r) => Rect.fromPoints(r.a, r.b).inflate(d / 2 + outer))
          .reduce((a, b) => a.expandToInclude(b));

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
      for (final run in runs) {
        for (final e in run.ends) {
          final from = diagram.screen(e.point, view, size);
          final to = Offset(from.dx.clamp(run.a.dx, run.b.dx), run.a.dy);
          if ((to - from).distance < 1) continue;
          canvas.drawLine(
            from,
            to,
            paint
              ..strokeWidth = lineWidth(e.line)
              ..color = _color(e.line, alphaAt(e.line)),
          );
        }
      }
      // A tap-out transfer's markers are joined by a dashed walk, as printed.
      for (int i = 1; i < runs.length; i++) {
        final a = (runs[i - 1].a + runs[i - 1].b) / 2, b = (runs[i].a + runs[i].b) / 2;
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
      for (final run in runs) {
        final length = run.b.dx - run.a.dx + d;
        final shape = RRect.fromRectAndRadius(
          Rect.fromCenter(center: (run.a + run.b) / 2, width: length, height: d),
          Radius.circular(d / 2),
        );
        if (lift > 0) {
          canvas.drawRRect(
            shape.inflate(outer).shift(const Offset(0, 1)),
            fill
              ..color = const Color(0xFF000000).withValues(alpha: .3 * lift.clamp(0.0, 1.0))
              ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3),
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
          canvas.save();
          canvas.clipRRect(shape);
          final part = length / run.codes.length;
          for (final (i, code) in run.codes.indexed) {
            final l = RailNetwork.lineOf(code);
            canvas.drawRect(
              Rect.fromLTWH(shape.left + part * i, shape.top, part + .5, d),
              fill..color = _color(l, alphaAt(l)),
            );
          }
          canvas.restore();
          paint
            ..strokeWidth = math.max(1.5, rim * .6)
            ..color = rimColor;
          for (int i = 1; i < run.codes.length; i++) {
            final x = shape.left + part * i;
            canvas.drawLine(Offset(x, shape.top), Offset(x, shape.bottom), paint);
          }
        } else {
          // A stop is a ringed dot on its line, filling with the line's colour as it lifts.
          canvas.drawRRect(shape, fill..color = _color(first, alpha));
          final hole = (d / 2 - math.max(1.2, d * .25)) * (1 - lift.clamp(0.0, 1.0));
          if (hole > 0) canvas.drawCircle(shape.center, hole, fill..color = paper);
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

      final mark = bounds;
      diagram.marks[s] = mark;
      // Faded stations don't push the names of a highlighted journey or line aside, only other
      // faded names.
      (alpha == 1 ? occupied : dim).add(mark.inflate(1));
      drawn.add(s);
    }

    // Names, emphasised and interchange stations first so they win collisions.
    drawn.sort((a, b) {
      int rank(Station s) => focus.contains(s)
          ? 0
          : active.contains(s)
          ? 1
          : s.codes.length > 1
          ? 2
          : 3;
      return rank(a).compareTo(rank(b));
    });
    diagram.labels.clear();
    final gap = (2 + z * .5).clamp(3.0, 6.0);
    // Names scale with the map as printed (3 units for MRT, 2.2 for LRT), within readable bounds,
    // in half-pixel steps so cached layouts are reused.
    double nameSize(int tier) =>
        ((tier == 2 ? (z * 2.0).clamp(9.5, 13.0) : (z * 2.75).clamp(10.5, 17.0)) * 2).round() / 2;
    final termini = line == null
        ? const <Station>{}
        : {
            for (final s in active)
              if (s.codes.length > 1 ||
                  rail.segments.where((e) => e.line == line && (e.a == s || e.b == s)).length < 2)
                s,
          };
    final screenRect = (Offset.zero & size).deflate(4);
    for (final s in drawn) {
      final emphasised = focus.contains(s);
      final tier = emphasised || s.codes.length > 1
          ? 0
          : _isLrt(s)
          ? 2
          : 1;
      if (!emphasised && !termini.contains(s) && z < const [1.2, 2.9, 4.2][tier]) continue;
      final m = diagram.marks[s]!;
      final faded = !emphasised && !active.contains(s) && emphasis > .5;
      final (_, sample) = _nameText(s, nameSize(tier), emphasised, faded, TextAlign.left);
      final w = sample.width, h = sample.height;
      final candidates = [
        ?_printed(s, m, w, h, gap),
        for (final side in {s.side, 'r', 'l', 'b', 't', 'tr', 'tl', 'br', 'bl'})
          _beside(side, m, w, h, gap),
      ];
      // The free place with the least track through it wins, leaning towards the printed side;
      // a place clear of track ends the search. Emphasised names also stay on screen; others keep
      // their side while panning.
      ({Rect box, TextAlign align})? best;
      double least = double.infinity;
      // Corner names may cut the empty corner of their own marker's bounds.
      final own = m.inflate(1);
      for (final (i, c) in candidates.indexed) {
        bool blocks(Rect o) => o != own && c.box.overlaps(o);
        if (occupied.any(blocks) || faded && dim.any(blocks)) continue;
        final inside =
            !emphasised ||
            screenRect.contains(c.box.topLeft) && screenRect.contains(c.box.bottomRight);
        final area = c.box.deflate(1.5);
        // Track through the name, in screen pixels.
        final crossed =
            diagram.crossings(
              Rect.fromPoints(
                diagram.map(area.topLeft, view, size),
                diagram.map(area.bottomRight, view, size),
              ).inflate(width / 2 / z),
            ) *
            z;
        final score = crossed + i * .7 + (inside ? 0 : 1e4);
        if (score < least) {
          least = score;
          best = c;
          if (crossed == 0 && inside) break;
        }
      }
      // A minor name with nowhere clear waits for a closer zoom rather than striking through
      // track; interchanges, the names riders navigate by, tolerate a little more.
      if (best == null ||
          !emphasised && !termini.contains(s) && least > (s.codes.length > 1 ? 24 : 10)) {
        continue;
      }
      final (halo, name) = _nameText(s, nameSize(tier), emphasised, faded, best.align);
      diagram.labels[s] = best.box;
      // Names keep a little apart so neighbours don't read as one.
      occupied.add(best.box.inflate(2));
      // Names of stations past the edge fade as they go, rather than vanishing at once.
      final c = m.center;
      final out = [-c.dx, c.dx - size.width, -c.dy, c.dy - size.height].reduce(math.max);
      final fade = 1 - (out / 48).clamp(0.0, 1.0);
      if (fade <= 0) continue;
      if (fade < 1) {
        canvas.saveLayer(
          best.box.inflate(3),
          Paint()..color = const Color(0xFF000000).withValues(alpha: fade),
        );
      }
      halo.paint(canvas, best.box.topLeft);
      name.paint(canvas, best.box.topLeft);
      if (fade < 1) canvas.restore();
    }
    if (fade > 0) {
      canvas.drawRect(
        Rect.fromLTWH(0, 0, size.width, fade),
        Paint()
          ..blendMode = BlendMode.dstOut
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            stops: const [0, .6, 1],
            colors: const [Color(0xFF000000), Color(0xE6000000), Color(0x00000000)],
          ).createShader(Rect.fromLTWH(0, 0, size.width, fade)),
      );
      canvas.restore();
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
  ({Rect box, TextAlign align})? _printed(Station s, Rect m, double w, double h, double gap) {
    final label = s.label;
    if (label == null) return null;
    final z = view.zoom;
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
