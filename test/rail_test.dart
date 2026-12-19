import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:transito/rail/diagram.dart';
import 'package:transito/rail/network.dart';

void main() {
  final rail = RailNetwork.decode(File('assets/mrt-v1.json.gz').readAsBytesSync());
  final s = rail.stations;
  Journey trip(String a, String b) => rail.plan(s[a]!, s[b]!);
  test('branches count actual changes', () {
    expect(trip('Tanah Merah', 'Changi Airport').legs.length, 1);
    expect(trip('Bedok', 'Changi Airport').legs.length, 2);
    expect(trip('Bedok', 'Changi Airport').legs.first.stops.last.name, 'Tanah Merah');
    expect(trip('Yew Tee', 'Jurong East').count, 4);
    expect(trip('Marina Bay', 'Tanjong Rhu').count, 2);
    expect(trip('HarbourFront', 'Marina Bay').count, 4);
    expect(trip('Punggol', 'Damai').count, 1);
    expect(trip('Punggol', 'Cove').count, 1);
  });
  test('changing lines costs a walk and a wait, so short hops do not win', () {
    final kentRidge = trip('Kaki Bukit', 'Kent Ridge');
    expect(kentRidge.legs.map((l) => l.line), ['DT', 'CC']);
    expect(trip('Tampines', 'Jurong East').legs.map((l) => l.line), ['EW']);
    expect(trip('Serangoon', 'Clementi').legs.map((l) => l.line), ['CC', 'EW']);
  });
  test('an interchange used as an endpoint carries no walking allowance', () {
    final a = trip('Pasir Ris', 'Tampines');
    final b = trip('Tampines', 'Tampines West');
    final c = trip('Pasir Ris', 'Tampines West');
    expect(a.seconds, a.legs.single.seconds);
    expect(b.seconds, b.legs.single.seconds);
    expect(c.seconds, a.seconds + b.seconds + RailNetwork.transferSeconds(s['Tampines']!));
  });
  test('invalid candidates cannot replace the active network', () {
    final data = jsonDecode(
      utf8.decode(gzip.decode(File('assets/mrt-v1.json.gz').readAsBytesSync())),
    );
    data['schema'] = 99;
    expect(() => RailNetwork(data), throwsFormatException);
    data['schema'] = 1;
    data['paths'][0]['ride'][0] = -5;
    expect(() => RailNetwork(data), throwsFormatException);
  });
  test('both sides of a loop are reachable and transferring loops needs a change', () {
    expect(trip('Cove', 'Soo Teck').legs.length, 2);
    expect(trip('Soo Teck', 'Cove').legs.length, 2);
    final quick = trip('Senja', 'Petir');
    final direct = rail.plan(s['Senja']!, s['Petir']!, fewest: true);
    expect(quick.stations.map((s) => s.name), ['Senja', 'Bukit Panjang', 'Petir']);
    expect(quick.legs.length, 2);
    expect(direct.legs.length, 1);
    expect(direct.count, 6);
  });
  test('service calendar handles exceptions, after midnight and expiry', () {
    expect(rail.services(DateTime.utc(2026, 12, 5)), contains('SERVICE_WE_20261206'));
    expect(rail.services(DateTime.utc(2027, 1, 4)), contains('SERVICE_WD_DTL_NEW'));
    expect(
      rail.departures(s['Bras Basah']!, DateTime.utc(2026, 12, 5)).any((t) => t.last > 28 * 3600),
      isTrue,
    );
    expect(
      rail
          .departures(s['Jurong East']!, DateTime.utc(2027, 1, 4))
          .where((t) => t.line == 'NS')
          .map((t) => t.last),
      contains(24 * 3600 + 26 * 60 + 30),
    );
  });
  test('diagram spatial grid measures crossings and hit-tests lines', () {
    final diagram = Diagram(rail);
    addTearDown(diagram.dispose);
    final seg = rail.geometry.entries.first;
    final mid = Offset.lerp(seg.value.first, seg.value[1], 0.5)!;
    const size = Size(400, 800);
    final view = (center: mid, zoom: 5.0);
    expect(diagram.crossings(Rect.fromCenter(center: mid, width: 6, height: 6)), greaterThan(0));
    expect(diagram.crossings(const Rect.fromLTWH(-500, -500, 10, 10)), 0);
    expect(diagram.lineAt(size.center(Offset.zero), view, size), seg.key.line);
    expect(diagram.lineAt(const Offset(-500, -500), view, size), isNull);
    final dhoby = s['Dhoby Ghaut']!;
    expect(
      diagram.stationAt(size.center(Offset.zero), (center: dhoby.point, zoom: 5.0), size),
      dhoby,
    );
  });
  test('equal-cost route ties keep existing boarding directions', () {
    final botanic = trip('Jurong East', 'Botanic Gardens');
    expect(botanic.legs.map((l) => l.line), ['EW', 'CC']);
    expect(botanic.legs.last.head, 'Clockwise');
    expect(trip('Jurong East', 'South View').legs.last.head, 'Choa Chu Kang Service B');
    final nicoll = trip('Dhoby Ghaut', 'Nicoll Highway');
    expect(nicoll.legs.single.line, 'CC');
    expect(nicoll.legs.single.head, 'Prince Edward Road');
  });
  test('lastTrain respects short-turn destinations and overnight service', () {
    // Direct NSL rides from Jurong East have distinct short-turn last trains:
    // Marina South Pier (Orchard) at 22:46:15, Toa Payoh (Bishan) at 23:28:15, Yew Tee at 00:26:30.
    final toOrchard = rail.plan(s['Jurong East']!, s['Orchard']!, fewest: true);
    final toBishan = rail.plan(s['Jurong East']!, s['Bishan']!, fewest: true);
    final toYewTee = trip('Jurong East', 'Yew Tee');

    final orchardDay = rail.lastTrain(toOrchard, at: DateTime.utc(2026, 12, 14, 14, 0))!;
    expect(orchardDay.status, LastTrainStatus.running);
    expect(orchardDay.hasWarning, isFalse);

    final orchardSoon = rail.lastTrain(toOrchard, at: DateTime.utc(2026, 12, 14, 22, 30))!;
    expect(orchardSoon.status, LastTrainStatus.soon);
    expect(orchardSoon.bottleneck, 0);
    expect(orchardSoon.lastDeparture, DateTime.utc(2026, 12, 14, 22, 46, 15));

    // At 22:50, Orchard has ended while Bishan (Toa Payoh short-turn) is still comfortably running.
    final orchardEnded = rail.lastTrain(toOrchard, at: DateTime.utc(2026, 12, 14, 22, 50))!;
    expect(orchardEnded.status, LastTrainStatus.ended);
    expect(orchardEnded.nextFirst, DateTime.utc(2026, 12, 15, 5, 16, 15));

    final bishanStillRunning = rail.lastTrain(toBishan, at: DateTime.utc(2026, 12, 14, 22, 50))!;
    expect(bishanStillRunning.status, LastTrainStatus.running);
    expect(bishanStillRunning.lastDeparture, DateTime.utc(2026, 12, 14, 23, 28, 15));

    // After midnight, Monday's Yew Tee short-turn (00:26:30) is still catchable.
    final yewTeeOvernight = rail.lastTrain(toYewTee, at: DateTime.utc(2026, 12, 15, 0, 15))!;
    expect(yewTeeOvernight.status, LastTrainStatus.soon);
    expect(yewTeeOvernight.lastDeparture, DateTime.utc(2026, 12, 15, 0, 26, 30));

    // Overnight shutdown transitions from ended to beforeFirst once closer to the first train.
    final earlyNight = rail.lastTrain(toOrchard, at: DateTime.utc(2026, 12, 15, 0, 30))!;
    expect(earlyNight.status, LastTrainStatus.ended);
    expect(earlyNight.nextFirst, DateTime.utc(2026, 12, 15, 5, 16, 15));

    final beforeFirst = rail.lastTrain(toOrchard, at: DateTime.utc(2026, 12, 15, 4, 30))!;
    expect(beforeFirst.status, LastTrainStatus.beforeFirst);
    expect(beforeFirst.nextFirst, DateTime.utc(2026, 12, 15, 5, 16, 15));
  });
  test('lastTrain detects transfer bottlenecks and missed connecting last trains', () {
    // 2-leg EW Tuas Link -> Tanah Merah (last 23:19:21) + CG Tanah Merah -> Changi Airport (last 23:52:41).
    final toAirport = rail.plan(s['Tuas Link']!, s['Changi Airport']!, fewest: true);
    expect(toAirport.legs.length, 2);
    expect(toAirport.legs[1].stops.first.name, 'Tanah Merah');

    final daytime = rail.lastTrain(toAirport, at: DateTime.utc(2026, 12, 14, 15, 0))!;
    expect(daytime.status, LastTrainStatus.running);
    expect(daytime.bottleneck, 1);

    final transferCutoff = daytime.lastDeparture;
    final soonAtTransfer = rail.lastTrain(
      toAirport,
      at: transferCutoff.subtract(const Duration(minutes: 15)),
    )!;
    expect(soonAtTransfer.status, LastTrainStatus.soon);
    expect(soonAtTransfer.bottleneck, 1);

    // Past the transfer cutoff, while Tuas Link still has trains running toward Tanah Merah.
    final missedTransfer = rail.lastTrain(
      toAirport,
      at: transferCutoff.add(const Duration(minutes: 15)),
    )!;
    expect(missedTransfer.status, LastTrainStatus.missedTransfer);
    expect(missedTransfer.bottleneck, 1);
    expect(missedTransfer.arrivalAt(1).isAfter(missedTransfer.legLasts[1]), isTrue);

    // Once Tuas Link's own last train has left, the journey is ended at origin.
    final ended = rail.lastTrain(toAirport, at: DateTime.utc(2026, 12, 14, 23, 30))!;
    expect(ended.status, LastTrainStatus.ended);
    expect(ended.bottleneck, 0);
  });
  test('lastTrain handles Circle Line Promenade shuttle handoff and extended hours', () {
    // Weekends run Dhoby Ghaut <-> Stadium shuttle instead of direct through-trains.
    final weekendOut = rail.lastTrain(
      trip('Dhoby Ghaut', 'Paya Lebar'),
      at: DateTime.utc(2026, 12, 12, 14, 0),
    )!;
    expect(weekendOut.status, LastTrainStatus.running);

    final weekendIn = rail.lastTrain(
      trip('Kent Ridge', 'Dhoby Ghaut'),
      at: DateTime.utc(2026, 12, 12, 14, 0),
    )!;
    expect(weekendIn.status, LastTrainStatus.running);

    // Weekday evening after direct Dhoby Ghaut through-trains end (~21:12 from MacPherson).
    final weekdayLate = rail.lastTrain(
      trip('MacPherson', 'Dhoby Ghaut'),
      at: DateTime.utc(2026, 12, 14, 22, 0),
    )!;
    expect(weekdayLate.status, LastTrainStatus.running);

    // Special extended-hours overnight service on 2026-12-05 -> 2026-12-06.
    final marathon = rail.lastTrain(
      trip('Bras Basah', 'Dhoby Ghaut'),
      at: DateTime.utc(2026, 12, 6, 3, 0),
    )!;
    expect(marathon.status, LastTrainStatus.running);
  });
}
