import 'dart:io';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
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
  test('an interchange used as an endpoint carries no walking allowance', () {
    final a = trip('Pasir Ris', 'Tampines');
    final b = trip('Tampines', 'Tampines West');
    final c = trip('Pasir Ris', 'Tampines West');
    expect(a.seconds, a.legs.single.seconds);
    expect(b.seconds, b.legs.single.seconds);
    expect(c.seconds, a.seconds + b.seconds + s['Tampines']!.walk!);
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
}
