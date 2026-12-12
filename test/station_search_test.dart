import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:transito/rail/network.dart';
import 'package:transito/widgets/rail/station_search_dialog.dart';

void main() {
  final rail = RailNetwork.decode(File('assets/mrt-v1.json.gz').readAsBytesSync());
  List<String> names(String query) => [for (final s in searchStations(rail, query)) s.name];

  test('a full code finds its station first, however it is typed', () {
    for (final query in ['NS22', 'ns22', 'ns 22', ' NS22 ']) {
      expect(names(query).first, 'Orchard', reason: query);
    }
  });

  test('names starting with the query come before names that only contain it', () {
    final results = names('bed');
    expect(results.first, startsWith('Bedok'));
    expect(results, containsAll(['Bedok', 'Bedok North', 'Bedok Reservoir']));
  });

  test('a word inside a name matches', () {
    expect(names('ghaut'), contains('Dhoby Ghaut'));
  });

  test('a partial code lists the stations it could be', () {
    final results = searchStations(rail, 'ns2');
    expect(results, isNotEmpty);
    expect(results.every((s) => s.codes.any((c) => c.startsWith('NS2'))), isTrue);
    expect(names('ns2').take(3), ['Bukit Batok', 'Novena', 'Newton']);
  });

  test('blank and unmatched queries find nothing', () {
    expect(names(''), isEmpty);
    expect(names('   '), isEmpty);
    expect(names('zzzz'), isEmpty);
  });
}
