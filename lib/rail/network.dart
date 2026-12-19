import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import 'package:collection/collection.dart';
import 'package:latlong2/latlong.dart';

typedef Json = Map<String, dynamic>;
typedef Departure = ({String line, String towards, String via, int first, int last});
typedef Segment = ({Station a, Station b, String line});

class Station {
  Station(this.name, Json data)
    : point = Offset(data['x'], data['y']),
      location = LatLng(data['lat'], data['lon']),
      codes = List<String>.from(data['codes']),
      badges = data['badges'] == null
          ? const []
          : [
              for (final p in data['badges'])
                Offset((p[0] as num).toDouble(), (p[1] as num).toDouble()),
            ],
      side = data['side'] ?? 'r',
      label = data['label'] == null ? null : Label(data['label']),
      walk = data['walk'],
      times = data['times'];

  final String name, side;
  final Label? label;
  final Offset point;
  final LatLng location;
  final List<String> codes;

  /// Each code's printed badge centre, in [codes] order; empty when the badges share [point].
  final List<Offset> badges;
  final int? walk;

  /// Where [code]'s line meets this station.
  Offset badge(String code) => badges.isEmpty ? point : badges[codes.indexOf(code)];
  final Json times;
}

/// A station name as printed on the official map: its line breaks, alignment, and box relative to
/// the station's badges, in map units.
class Label {
  Label(Json data)
    : text = data['text'],
      align = data['align'],
      box = Rect.fromLTRB(
        (data['box'][0] as num).toDouble(),
        (data['box'][1] as num).toDouble(),
        (data['box'][2] as num).toDouble(),
        (data['box'][3] as num).toDouble(),
      );

  final String text, align;
  final Rect box;
}

class Leg {
  Leg(this.line, this.head, this.stops, this.seconds);
  final String line, head;
  final List<Station> stops;
  final int seconds;
}

class Journey {
  Journey(this.legs, this.seconds);
  final List<Leg> legs;
  final int seconds;
  int get count => legs.fold(0, (n, l) => n + l.stops.length - 1);
  List<Station> get stations => [
    legs.first.stops.first,
    for (final leg in legs) ...leg.stops.skip(1),
  ];
}

enum LastTrainStatus {
  /// Comfortable margin before the last train.
  running,

  /// Within [RailNetwork.lastTrainWarningWindow] of the last departure that completes the journey.
  soon,

  /// The first leg is still running, but a connecting last train will be missed.
  missedTransfer,

  /// The journey's last train has already departed for the service day.
  ended,

  /// Overnight shutdown is closer to today's first train than yesterday's last train.
  beforeFirst,
}

/// Last-train timing assessment for a [Journey] at a given SGT instant.
class JourneyLastTrain {
  const JourneyLastTrain({
    required this.status,
    required this.at,
    required this.bottleneck,
    required this.legFirsts,
    required this.legLasts,
    required this.cutoffs,
    required this.elapsed,
    this.nextFirst,
  });

  final LastTrainStatus status;

  /// The SGT instant (as UTC wall-clock fields) this assessment was computed for.
  final DateTime at;

  /// The leg governing the warning:
  /// - [LastTrainStatus.running] / [LastTrainStatus.soon]: leg with the earliest cutoff;
  /// - [LastTrainStatus.missedTransfer]: first transfer leg (`> 0`) whose cutoff has passed;
  /// - [LastTrainStatus.ended] / [LastTrainStatus.beforeFirst]: `0`.
  final int bottleneck;

  /// First and last scheduled departure for each leg on the active service day.
  final List<DateTime> legFirsts;
  final List<DateTime> legLasts;

  /// Latest departure from the origin station that still catches each leg.
  final List<DateTime> cutoffs;

  /// Cumulative ride + transfer walk seconds from the origin to each leg's boarding station.
  final List<int> elapsed;

  /// Next first train from the origin station (when service has ended, not started, or a transfer
  /// is missed).
  final DateTime? nextFirst;

  /// Latest departure from the origin station to complete the journey.
  DateTime get lastDeparture => cutoffs[bottleneck];

  /// Time left until [lastDeparture] (negative once missed).
  Duration get remaining => lastDeparture.difference(at);

  /// Time left until leg [i]'s cutoff (negative once missed).
  Duration remainingFor(int i) => cutoffs[i].difference(at);

  /// Estimated arrival time at leg [i]'s boarding station when leaving at [at].
  DateTime arrivalAt(int i) => at.add(Duration(seconds: elapsed[i]));

  bool get hasWarning => status != LastTrainStatus.running;
  bool get isCatchable => status == LastTrainStatus.running || status == LastTrainStatus.soon;
}

typedef _ServiceWindow = ({int first, int last});
typedef _JourneyDay = ({
  List<DateTime> legFirsts,
  List<DateTime> legLasts,
  List<DateTime> cutoffs,
  List<int> elapsed,
  int bottleneck,
});

class _RouteNode {
  const _RouteNode(this.prev, this.leg, this.seconds, this.count);
  final _RouteNode? prev;
  final Leg? leg;
  final int seconds;
  final int count;
}

class RailNetwork {
  static final _weekMask = RegExp(r'^[01]{7}$');

  static RailNetwork decode(List<int> bytes) =>
      RailNetwork(jsonDecode(utf8.decode(gzip.decode(bytes))));
  RailNetwork(Json data) : calendar = data['calendar'], exceptions = data['exceptions'] {
    if (data['schema'] != 1 || calendar.isEmpty) {
      throw const FormatException('Unsupported rail data');
    }
    // The island behind the lines, as the artwork draws it; older data has none.
    List<List<Offset>> rings(Object? list) => [
      for (final ring in (list as List?) ?? const [])
        [for (final p in ring) Offset((p[0] as num).toDouble(), (p[1] as num).toDouble())],
    ];
    land.addAll(rings(data['coast']?['land']));
    water.addAll(rings(data['coast']?['water']));
    for (final e in (data['lines'] as Json).entries) {
      names[e.key] = e.value[0];
      colors[e.key] = Color(0xff000000 | int.parse(e.value[1], radix: 16));
    }
    for (final e in (data['stations'] as Json).entries) {
      final s = Station(e.key, e.value);
      if (!s.point.isFinite ||
          !s.location.latitude.isFinite ||
          !s.location.longitude.isFinite ||
          s.times.isEmpty ||
          s.codes.isEmpty ||
          (s.walk ?? 0) < 0) {
        throw FormatException(s.name);
      }
      stations[s.name] = s;
      for (final c in s.codes) {
        if (byCode.containsKey(c)) throw FormatException(c);
        byCode[c] = s;
      }
      for (final t in s.times.entries) {
        if (t.key.split('|').length != 3 || !names.containsKey(t.key.split('|').first)) {
          throw FormatException(t.key);
        }
        for (final pair in (t.value as Json).values) {
          if (pair[0] is! int || pair[1] is! int || pair[1] < pair[0]) throw FormatException(t.key);
        }
      }
    }
    for (final e in calendar.entries) {
      final entry = e.value;
      final String sStart = entry[0], sEnd = entry[1], mask = entry[2];
      if (!_weekMask.hasMatch(mask) || DateTime.parse(sStart).isAfter(DateTime.parse(sEnd))) {
        throw const FormatException('Invalid service week');
      }
      final start = int.parse(sStart);
      final end = int.parse(sEnd);
      _calendarRows.add((id: e.key, start: start, end: end, mask: mask));
      if (end > validUntil) validUntil = end;
    }
    for (final path in data['paths']) {
      final String line = path['line'];
      final codes = List<String>.from(path['codes']);
      final ride = List<int>.from(path['ride']);
      if (!names.containsKey(line) || ride.length != codes.length - 1 || ride.any((s) => s <= 0)) {
        throw FormatException(line);
      }
      // The Circle Line's loop can be boarded on either side of the feed's sequence boundary.
      final loop = line == 'CC' && codes.first == codes.last;
      for (int i = 0; i < ride.length; i++) {
        final a = byCode[codes[i]]!;
        final b = byCode[codes[i + 1]]!;
        if (!segments.contains((a: b, b: a, line: line))) {
          final key = [codes[i], codes[i + 1]]..sort();
          // Each curve is the printed stroke from one station's cut to the next, drawn as is.
          final piece = [
            for (final p in data['curves'][key.join('|')])
              Offset((p[0] as num).toDouble(), (p[1] as num).toDouble()),
          ];
          final segment = (a: a, b: b, line: line);
          segments.add(segment);
          geometry[segment] = piece.length < 2
              ? [a.badge(codes[i]), b.badge(codes[i + 1])]
              : codes[i] == key.first
              ? piece
              : piece.reversed.toList();
        }
        final stops = [a];
        int duration = 0;
        for (int j = i; j < (loop ? i + ride.length - 1 : ride.length); j++) {
          final k = j % ride.length;
          if (j > i) duration += (data['dwell'][codes[k]] as int?) ?? 0;
          duration += ride[k];
          final end = byCode[codes[k + 1]]!;
          stops.add(end);
          if (a != end) {
            final leg = Leg(line, path['head'], List.of(stops), duration);
            (rides[a] ??= []).add(leg);
            (_directRides[(a, line, end)] ??= []).add(leg);
          }
        }
      }
    }
    final seen = <Station>{};
    void visit(Station s) {
      if (!seen.add(s)) return;
      for (final leg in rides[s]!) {
        visit(leg.stops.last);
      }
    }

    visit(stations.values.first);
    if (seen.length != stations.length || byCode.keys.any((c) => !colors.containsKey(lineOf(c)))) {
      throw const FormatException('Disconnected network');
    }
  }
  final Map<String, Station> stations = {}, byCode = {};
  final Map<String, String> names = {};
  final Map<String, Color> colors = {};
  final Set<Segment> segments = {};
  final Map<Segment, List<Offset>> geometry = {};

  /// The coastline in map units: land rings, and water (the river and bays) cut into them.
  final List<List<Offset>> land = [], water = [];
  final Map<Station, List<Leg>> rides = {};
  final Map<(Station, String, Station), List<Leg>> _directRides = {};
  final List<({String id, int start, int end, String mask})> _calendarRows = [];
  final Json calendar, exceptions;
  int validUntil = 0;

  static String lineOf(String code) => switch (code.substring(0, 2)) {
    'ST' || 'SE' || 'SW' => 'SK',
    'PT' || 'PE' || 'PW' => 'PG',
    final prefix => prefix,
  };

  // A single train must cover the exact sequence. On the Bukit Panjang loop,
  // changing trains can reach the same endpoint via the other side of the loop.
  bool _continuous(Leg a, Leg b) {
    if (a.line != b.line) return false;
    final candidates = _directRides[(a.stops.first, a.line, b.stops.last)];
    if (candidates == null) return false;
    final aStops = a.stops;
    final bStops = b.stops;
    final aLen = aStops.length;
    final bLen = bStops.length;
    final total = aLen + bLen - 1;
    for (final direct in candidates) {
      final dStops = direct.stops;
      if (dStops.length != total) continue;
      var match = true;
      for (int i = 0; i < aLen; i++) {
        if (dStops[i] != aStops[i]) {
          match = false;
          break;
        }
      }
      if (!match) continue;
      final offset = aLen - 1;
      for (int i = 1; i < bLen; i++) {
        if (dStops[offset + i] != bStops[i]) {
          match = false;
          break;
        }
      }
      if (match) return true;
    }
    return false;
  }

  /// Walk assumed at an interchange whose data gives none.
  static const defaultTransferWalk = 120;

  /// Average wait for the next train after changing lines.
  static const transferWait = 240;

  /// What changing lines at [station] costs a journey: the walk between platforms plus the wait.
  /// Without it, changes are free and the planner chains lines to save a minute.
  static int transferSeconds(Station station) =>
      (station.walk ?? defaultTransferWalk) + transferWait;

  // Each outgoing leg represents a single train, including loop and short-turn variants.
  Journey plan(Station from, Station to, {bool fewest = false}) {
    if (from == to) throw ArgumentError('Choose two different stations');
    int compare(_RouteNode a, _RouteNode b) {
      final time = a.seconds.compareTo(b.seconds);
      final changes = a.count.compareTo(b.count);
      return fewest ? (changes == 0 ? time : changes) : (time == 0 ? changes : time);
    }

    final queue = PriorityQueue<_RouteNode>(compare)..add(const _RouteNode(null, null, 0, 0));
    final visited = <(Station, String)>{};
    while (queue.isNotEmpty) {
      final node = queue.removeFirst();
      final prev = node.leg;
      final here = prev?.stops.last ?? from;
      if (here == to) {
        final legs = <Leg>[];
        for (_RouteNode? cur = node; cur != null && cur.leg != null; cur = cur.prev) {
          legs.add(cur.leg!);
        }
        return Journey(legs.reversed.toList(), node.seconds);
      }
      if (!visited.add((here, prev?.line ?? ''))) continue;
      final nextCount = node.count + 1;
      for (final leg in rides[here]!) {
        if (visited.contains((leg.stops.last, leg.line))) continue;
        // Never split a continuous ride to avoid intermediate dwell time.
        if (prev != null && _continuous(prev, leg)) continue;
        final change = prev != null && prev.line != leg.line ? transferSeconds(here) : 0;
        queue.add(_RouteNode(node, leg, node.seconds + leg.seconds + change, nextCount));
      }
    }
    throw StateError('No route');
  }

  static DateTime now() => DateTime.now().toUtc().add(const Duration(hours: 8));
  static int dateKey(DateTime d) => d.year * 10000 + d.month * 100 + d.day;
  Set<String> services(DateTime day) {
    final date = dateKey(day);
    final active = <String>{};
    int? fallback;
    final weekdayIdx = day.weekday - 1;
    if (date > validUntil) {
      // Use the last recurring service for this weekday, ignoring one-off overrides.
      for (final row in _calendarRows) {
        if (row.start == row.end || row.mask[weekdayIdx] != '1') continue;
        final last = DateTime.parse('${row.end}T000000Z');
        final match = dateKey(last.subtract(Duration(days: (last.weekday - day.weekday) % 7)));
        if (match >= row.start && match > (fallback ?? 0)) fallback = match;
      }
    }
    final target = fallback ?? date;
    for (final row in _calendarRows) {
      if (fallback != null && row.start == row.end) continue;
      if (target >= row.start && target <= row.end && row.mask[weekdayIdx] == '1') {
        active.add(row.id);
      }
    }
    for (final e in ((exceptions['$date'] as Json?) ?? {}).entries) {
      if (e.value) {
        active.add(e.key);
      } else {
        active.remove(e.key);
      }
    }
    return active;
  }

  List<Departure> departures(Station station, DateTime day) {
    final active = services(day);
    final result = <Departure>[];
    for (final e in station.times.entries) {
      final rows = (e.value as Json).entries.where((r) => active.contains(r.key));
      if (rows.isEmpty) continue;
      final parts = e.key.split('|');
      result.add((
        line: parts[0],
        towards: parts[1],
        via: parts[2],
        first: rows.map((r) => r.value[0] as int).min,
        last: rows.map((r) => r.value[1] as int).max,
      ));
    }
    return result
      ..sort((a, b) => a.line == b.line ? b.last.compareTo(a.last) : a.line.compareTo(b.line));
  }

  /// How far ahead of the last train a journey warns the rider.
  static const Duration lastTrainWarningWindow = Duration(minutes: 30);

  static bool _startsWith(List<Station> stops, List<Station> prefix) {
    if (stops.length < prefix.length) return false;
    for (int i = 0; i < prefix.length; i++) {
      if (stops[i] != prefix[i]) return false;
    }
    return true;
  }

  int? _legDuration(String line, List<Station> stops) {
    final candidates = _directRides[(stops.first, line, stops.last)];
    if (candidates == null) return null;
    for (final leg in candidates) {
      if (leg.stops.length == stops.length && _startsWith(leg.stops, stops)) return leg.seconds;
    }
    return null;
  }

  /// Earliest and latest direct train leaving [stops.first] that travels all of [stops] on [line].
  _ServiceWindow? _directWindow(String line, List<Station> stops, Set<String> active) {
    final start = stops.first;
    final nextName = stops[1].name;
    int? first, last;
    for (final e in start.times.entries) {
      final parts = e.key.split('|');
      if (parts[0] != line || parts[2] != nextName) continue;
      final rows = (e.value as Json).entries.where((r) => active.contains(r.key));
      if (rows.isEmpty) continue;
      final towards = parts[1];
      final target = stations[towards];
      bool covers;
      if (target != null) {
        final direct = _directRides[(start, line, target)];
        covers = direct != null && direct.any((r) => _startsWith(r.stops, stops));
      } else {
        final fromStart = rides[start];
        covers =
            fromStart != null &&
            fromStart.any(
              (r) => r.line == line && r.head == towards && _startsWith(r.stops, stops),
            );
        // Dhoby Ghaut branch trains joining the Circle Line Anticlockwise loop share the loop's
        // headsign even though the loop path starts at Promenade.
        if (!covers &&
            line == 'CC' &&
            towards == 'Anticlockwise' &&
            (start.name == 'Dhoby Ghaut' ||
                start.name == 'Bras Basah' ||
                start.name == 'Esplanade')) {
          final promenadeIdx = stops.indexWhere((s) => s.name == 'Promenade');
          covers =
              promenadeIdx < 0 ||
              promenadeIdx == stops.length - 1 ||
              stops[promenadeIdx + 1].name == 'Nicoll Highway';
        }
      }
      if (!covers) continue;
      final rowFirst = rows.map((r) => r.value[0] as int).min;
      final rowLast = rows.map((r) => r.value[1] as int).max;
      first = first == null ? rowFirst : math.min(first, rowFirst);
      last = last == null ? rowLast : math.max(last, rowLast);
    }
    return first == null ? null : (first: first, last: last!);
  }

  /// Operating window for [leg], including the Circle Line Promenade shuttle-to-loop handoff
  /// when through-trains from the Dhoby Ghaut branch have stopped for the day or weekend.
  _ServiceWindow? _legWindow(Leg leg, Set<String> active) {
    var window = _directWindow(leg.line, leg.stops, active);
    if (leg.line == 'CC') {
      final promenade = stations['Promenade'];
      final idx = promenade == null ? -1 : leg.stops.indexOf(promenade);
      if (idx > 0 && idx < leg.stops.length - 1) {
        final part1 = leg.stops.sublist(0, idx + 1);
        final part2 = leg.stops.sublist(idx);
        final w1 = _directWindow('CC', part1, active);
        final w2 = _directWindow('CC', part2, active);
        final dur1 = _legDuration('CC', part1);
        if (w1 != null && w2 != null && dur1 != null) {
          final sFirst = math.max(w1.first, w2.first - dur1);
          final sLast = math.min(w1.last, w2.last - dur1);
          if (sFirst <= sLast) {
            window = window == null
                ? (first: sFirst, last: sLast)
                : (first: math.min(window.first, sFirst), last: math.max(window.last, sLast));
          }
        }
      }
    }
    return window;
  }

  _JourneyDay? _journeyDay(Journey journey, DateTime day) {
    final active = services(day);
    final legs = journey.legs;
    final legFirsts = <DateTime>[];
    final legLasts = <DateTime>[];
    final cutoffs = <DateTime>[];
    final elapsed = <int>[];
    int total = 0;
    int bottleneck = 0;
    for (int i = 0; i < legs.length; i++) {
      final leg = legs[i];
      if (i > 0) {
        final prev = legs[i - 1];
        total += prev.seconds + (prev.line != leg.line ? (leg.stops.first.walk ?? 0) : 0);
      }
      final window = _legWindow(leg, active);
      if (window == null) return null;
      final first = day.add(Duration(seconds: window.first));
      final last = day.add(Duration(seconds: window.last));
      final cutoff = last.subtract(Duration(seconds: total));
      elapsed.add(total);
      legFirsts.add(first);
      legLasts.add(last);
      cutoffs.add(cutoff);
      if (cutoff.isBefore(cutoffs[bottleneck])) bottleneck = i;
    }
    return (
      legFirsts: legFirsts,
      legLasts: legLasts,
      cutoffs: cutoffs,
      elapsed: elapsed,
      bottleneck: bottleneck,
    );
  }

  JourneyLastTrain _fromDay(
    _JourneyDay plan, {
    required LastTrainStatus status,
    required DateTime at,
    required int bottleneck,
    DateTime? nextFirst,
  }) => JourneyLastTrain(
    status: status,
    at: at,
    bottleneck: bottleneck,
    legFirsts: plan.legFirsts,
    legLasts: plan.legLasts,
    cutoffs: plan.cutoffs,
    elapsed: plan.elapsed,
    nextFirst: nextFirst,
  );

  /// Assesses whether [journey] can still be completed at [at] (SGT; defaults to [now]) or if a
  /// last-train warning applies.
  JourneyLastTrain? lastTrain(
    Journey journey, {
    DateTime? at,
    Duration warningWindow = lastTrainWarningWindow,
  }) {
    final raw = at ?? now();
    final t = DateTime.utc(raw.year, raw.month, raw.day, raw.hour, raw.minute, raw.second);
    final today = DateTime.utc(t.year, t.month, t.day);
    final yesterday = today.subtract(const Duration(days: 1));
    final tomorrow = today.add(const Duration(days: 1));

    final yPlan = _journeyDay(journey, yesterday);
    final tPlan = _journeyDay(journey, today);

    // 1. After midnight while yesterday's service is still running for this journey.
    if (yPlan != null) {
      final yCutoff = yPlan.cutoffs[yPlan.bottleneck];
      if (!t.isAfter(yCutoff)) {
        final remaining = yCutoff.difference(t);
        return _fromDay(
          yPlan,
          status: remaining <= warningWindow ? LastTrainStatus.soon : LastTrainStatus.running,
          at: t,
          bottleneck: yPlan.bottleneck,
        );
      }
      if (!t.isAfter(yPlan.legLasts.first)) {
        final firstMissed = _firstMissedTransfer(yPlan, t);
        return _fromDay(
          yPlan,
          status: LastTrainStatus.missedTransfer,
          at: t,
          bottleneck: firstMissed,
          nextFirst: tPlan?.legFirsts.first,
        );
      }
    }

    if (tPlan == null) return null;

    // 2. Overnight shutdown between yesterday's last train and today's first train.
    if (t.isBefore(tPlan.legFirsts.first)) {
      if (yPlan == null ||
          tPlan.legFirsts.first.difference(t) < t.difference(yPlan.legLasts.first)) {
        return _fromDay(
          tPlan,
          status: LastTrainStatus.beforeFirst,
          at: t,
          bottleneck: 0,
          nextFirst: tPlan.legFirsts.first,
        );
      }
      return _fromDay(
        yPlan,
        status: LastTrainStatus.ended,
        at: t,
        bottleneck: 0,
        nextFirst: tPlan.legFirsts.first,
      );
    }

    // 3. Today's service is still catchable.
    final tCutoff = tPlan.cutoffs[tPlan.bottleneck];
    if (!t.isAfter(tCutoff)) {
      final remaining = tCutoff.difference(t);
      return _fromDay(
        tPlan,
        status: remaining <= warningWindow ? LastTrainStatus.soon : LastTrainStatus.running,
        at: t,
        bottleneck: tPlan.bottleneck,
      );
    }

    // 4. Past today's cutoff: either a connecting transfer will be missed, or origin has ended.
    final nextFirst = _journeyDay(journey, tomorrow)?.legFirsts.first;
    if (!t.isAfter(tPlan.legLasts.first)) {
      return _fromDay(
        tPlan,
        status: LastTrainStatus.missedTransfer,
        at: t,
        bottleneck: _firstMissedTransfer(tPlan, t),
        nextFirst: nextFirst,
      );
    }
    return _fromDay(
      tPlan,
      status: LastTrainStatus.ended,
      at: t,
      bottleneck: 0,
      nextFirst: nextFirst,
    );
  }

  static int _firstMissedTransfer(_JourneyDay plan, DateTime t) {
    for (int i = 1; i < plan.cutoffs.length; i++) {
      if (t.isAfter(plan.cutoffs[i])) return i;
    }
    return plan.bottleneck;
  }
}
