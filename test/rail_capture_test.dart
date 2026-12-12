// Renders the MRT map's main states to PNGs for visual review. Skipped unless run with
// --dart-define=RAIL_CAPTURE=<output directory>.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:transito/models/app/app_colors.dart';
import 'package:transito/rail/network.dart';
import 'package:transito/screens/main/mrt_map_screen.dart';

const _output = String.fromEnvironment('RAIL_CAPTURE');

Future<void> _loadFonts() async {
  final dmSans = FontLoader('DMSans');
  for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold', 'ExtraBold']) {
    dmSans.addFont(rootBundle.load('assets/fonts/DMSans-$weight.ttf'));
  }
  await dmSans.load();
  final symbols = Directory('${Platform.environment['HOME']}/.pub-cache/hosted/pub.dev')
      .listSync()
      .whereType<Directory>()
      .where((d) => d.path.contains('material_symbols_icons-'))
      .map((d) => File('${d.path}/lib/fonts/MaterialSymbolsRounded.ttf'))
      .where((f) => f.existsSync())
      .last;
  await (FontLoader(
    'packages/material_symbols_icons/MaterialSymbolsRounded',
  )..addFont(Future.value(ByteData.sublistView(symbols.readAsBytesSync())))).load();
}

void main() {
  final rail = RailNetwork.decode(File('assets/mrt-v1.json.gz').readAsBytesSync());
  for (final dark in [false, true]) {
    testWidgets('capture MRT map states (dark: $dark)', skip: _output.isEmpty, (tester) async {
      await tester.runAsync(_loadFonts);
      const size = Size(402, 874);
      tester.view.physicalSize = size * 3;
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      final key = GlobalKey<MrtMapState>();
      final boundary = GlobalKey();
      final colors = AppColors()
        ..updateLocalColorScheme(
          const Color(0xFF7E6BFF),
          dark ? Brightness.dark : Brightness.light,
        );
      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: colors,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: ThemeData(fontFamily: 'DMSans', colorScheme: colors.scheme),
            home: RepaintBoundary(
              key: boundary,
              child: Scaffold(
                body: MediaQuery(
                  data: const MediaQueryData(
                    size: size,
                    devicePixelRatio: 3,
                    padding: EdgeInsets.only(top: 62, bottom: 96),
                  ),
                  child: MrtMapScreen(key: key, rail: rail, glass: true, onStreet: (_) {}),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final state = key.currentState!;
      final theme = dark ? 'dark' : 'light';
      Future<void> capture(String name) async {
        await tester.pumpAndSettle();
        final box = boundary.currentContext!.findRenderObject() as RenderRepaintBoundary;
        await tester.runAsync(() async {
          final image = await box.toImage(pixelRatio: 2);
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          File('$_output/$name-$theme.png').writeAsBytesSync(bytes!.buffer.asUint8List());
        });
      }

      await capture('1-overview');
      state.showStation(rail.stations['Dhoby Ghaut']!);
      await capture('2-station');
      state.toggleSheet();
      await capture('3-station-expanded');
      state.showStation(rail.stations['Bukit Panjang']!);
      await capture('4-station-walk');
      state.endpoints(rail.stations['Jurong East'], null);
      await capture('5-planning');
      state.endpoints(rail.stations['Jurong East'], rail.stations['Promenade']);
      await capture('6-journey');
      state.toggleSheet();
      await capture('7-journey-expanded');
      state.clear();
      await tester.pumpAndSettle();
      state.showLine('CC');
      await capture('8-line');
      state.clear();
      await tester.pumpAndSettle();
      state.move(rail.stations['Raffles Place']!.point, 8);
      await capture('9-zoomed');
      final macpherson = rail.stations['MacPherson']!.point;
      state.move((macpherson + rail.stations['Paya Lebar']!.point) / 2, 6);
      await capture('10-macpherson');
      state.move(rail.stations['Holland Village']!.point, 6);
      await capture('11-buona-vista');
      state.move(rail.stations['Dhoby Ghaut']!.point, 0);
      await capture('12-zoomed-out');
    });
  }
}
