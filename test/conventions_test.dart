// Repo conventions that used to live as prose in AGENTS.md, enforced instead.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Enum value names in lib/models/enums/ are persisted and serialized, so existing names must
/// never be renamed or removed. Add new values here when you add them to an enum.
const serializedEnumNames = {
  'AppThemeMode': ['LIGHT', 'DARK', 'SYSTEM'],
  'BusOperator': ['SBST', 'SMRT', 'TTS', 'GAS', 'NUS', 'NA'],
  'BusType': ['SD', 'DD', 'BD', 'NA'],
  'CrowdLvl': ['SEA', 'SDA', 'LSD', 'NA'],
  'SearchMode': ['PLACES', 'STOPS', 'SERVICES'],
};

/// Ratchets: hard-coded colours and ad-hoc TextStyles that predate the theme/typography rules.
/// Use `Theme.of(context).colorScheme` and `lib/models/app/app_typography.dart` instead; these
/// numbers may only go down.
const maxHardCodedColors = 47;
const maxAdHocTextStyles = 44;

Iterable<File> dartFiles(String dir) => Directory(dir)
    .listSync(recursive: true)
    .whereType<File>()
    .where((f) => f.path.endsWith('.dart') && !f.path.endsWith('.g.dart'));

int count(Iterable<File> files, RegExp pattern) =>
    files.fold(0, (sum, f) => sum + pattern.allMatches(f.readAsStringSync()).length);

void main() {
  final lib = dartFiles('lib').toList();

  test('Material Symbols render through AppSymbol, not Icon', () {
    final offenders = lib
        .where((f) => !f.path.endsWith('app_symbol.dart'))
        .where((f) => RegExp(r'\bIcon\(').hasMatch(f.readAsStringSync()))
        .map((f) => f.path);
    expect(offenders, isEmpty);
  });

  test('serialized enum value names are preserved', () {
    final source = dartFiles('lib/models/enums').map((f) => f.readAsStringSync()).join('\n');
    for (final MapEntry(key: name, value: values) in serializedEnumNames.entries) {
      final body = RegExp('enum $name\\s*\\{([^}]*)\\}').firstMatch(source)?.group(1);
      expect(body, isNotNull, reason: 'enum $name is gone');
      final declared = RegExp(
        r'^\s*([A-Za-z_]\w*)\s*[,(;]?',
        multiLine: true,
      ).allMatches(body!.replaceAll(RegExp(r'//.*'), '')).map((m) => m.group(1)).toSet();
      for (final value in values) {
        expect(declared, contains(value), reason: '$name.$value is serialized; keep its name');
      }
    }
  });

  test('HTTP services extend BaseApiService and throw typed API exceptions', () {
    for (final file in dartFiles('lib/global/services')) {
      final source = file.readAsStringSync();
      if (file.path.endsWith('base_api_service.dart')) continue;
      if (source.contains("package:http/")) {
        expect(source, contains('extends BaseApiService'), reason: file.path);
      }
      expect(
        source,
        isNot(contains('throw Exception(')),
        reason: '${file.path}: throw ApiException/NetworkException/ApiParsingException',
      );
    }
  });

  test('hard-coded colours do not grow', () {
    expect(
      count(lib, RegExp(r'\bColors\.(?!transparent)[a-z]')),
      lessThanOrEqualTo(maxHardCodedColors),
    );
  });

  test('ad-hoc TextStyles do not grow', () {
    final files = lib.where((f) => !f.path.endsWith('app_typography.dart'));
    expect(count(files, RegExp(r'\bTextStyle\(')), lessThanOrEqualTo(maxAdHocTextStyles));
  });
}
