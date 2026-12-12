import 'dart:convert';
import 'dart:io';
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

class RailNetwork {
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
    for (final entry in calendar.values) {
      if (!RegExp(r'^[01]{7}$').hasMatch(entry[2]) ||
          DateTime.parse(entry[0]).isAfter(DateTime.parse(entry[1]))) {
        throw const FormatException('Invalid service week');
      }
      final end = int.parse(entry[1]);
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
          if (a != end) (rides[a] ??= []).add(Leg(line, path['head'], List.of(stops), duration));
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
    for (final direct in rides[a.stops.first]!) {
      if (direct.line != a.line ||
          direct.stops.last != b.stops.last ||
          direct.stops.length != a.stops.length + b.stops.length - 1) {
        continue;
      }
      if (const ListEquality<Station>().equals(direct.stops, [...a.stops, ...b.stops.skip(1)])) {
        return true;
      }
    }
    return false;
  }

  // Each outgoing leg represents a single train, including loop and short-turn variants.
  Journey plan(Station from, Station to, {bool fewest = false}) {
    if (from == to) throw ArgumentError('Choose two different stations');
    int compare(Journey a, Journey b) {
      final time = a.seconds.compareTo(b.seconds);
      final changes = a.legs.length.compareTo(b.legs.length);
      return fewest ? (changes == 0 ? time : changes) : (time == 0 ? changes : time);
    }

    final queue = PriorityQueue<Journey>(compare)..add(Journey([], 0));
    final visited = <(Station, String)>{};
    while (queue.isNotEmpty) {
      final path = queue.removeFirst();
      final prev = path.legs.lastOrNull;
      final here = prev?.stops.last ?? from;
      if (here == to) return path;
      if (!visited.add((here, prev?.line ?? ''))) continue;
      for (final leg in rides[here]!) {
        if (visited.contains((leg.stops.last, leg.line))) continue;
        // Never split a continuous ride to avoid intermediate dwell time.
        if (prev != null && _continuous(prev, leg)) continue;
        final walk = prev != null && prev.line != leg.line ? here.walk ?? 0 : 0;
        queue.add(Journey([...path.legs, leg], path.seconds + leg.seconds + walk));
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
    if (date > validUntil) {
      // Use the last recurring service for this weekday, ignoring one-off overrides.
      for (final row in calendar.values) {
        if (row[0] == row[1] || row[2][day.weekday - 1] != '1') continue;
        final last = DateTime.parse('${row[1]}T000000Z');
        final match = dateKey(last.subtract(Duration(days: (last.weekday - day.weekday) % 7)));
        if (match >= int.parse(row[0]) && match > (fallback ?? 0)) fallback = match;
      }
    }
    for (final e in calendar.entries) {
      final row = e.value;
      if (fallback != null && row[0] == row[1]) continue;
      if ((fallback ?? date) >= int.parse(row[0]) &&
          (fallback ?? date) <= int.parse(row[1]) &&
          row[2][day.weekday - 1] == '1') {
        active.add(e.key);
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
}
