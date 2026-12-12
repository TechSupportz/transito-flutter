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
import 'package:transito/widgets/rail/rail_badge.dart';

void main() {
  final rail = RailNetwork.decode(File('assets/mrt-v1.json.gz').readAsBytesSync());
  testWidgets('compact panel, reduced motion, schedule and street handoff', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final key = GlobalKey<MrtMapState>();
    Station? pin;
    await tester.pumpWidget(
      ChangeNotifierProvider(
        create: (_) => AppColors(),
        child: MaterialApp(
          home: Scaffold(
            body: MediaQuery(
              data: const MediaQueryData(
                disableAnimations: true,
                padding: EdgeInsets.only(top: 32),
              ),
              child: MrtMapScreen(
                key: key,
                rail: rail,
                glass: false,
                onStreet: (station) => pin = station,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final state = key.currentState!;
    state.showStation(rail.stations['Tampines']!);
    await tester.pumpAndSettle();
    expect(state.camera.isAnimating, isFalse);
    state.toggleSheet();
    await tester.pumpAndSettle();
    expect(find.text('First and last trains'), findsOneWidget);
    expect(state.expanded, isTrue);
    await tester.tap(find.byTooltip('Show on street map'));
    expect(pin?.name, 'Tampines');
    state.endpoints(rail.stations['Bedok'], rail.stations['Changi Airport']);
    await tester.pumpAndSettle();
    expect(state.reveal.isAnimating, isFalse);
    await tester.tap(find.byTooltip('Swap stations'));
    await tester.pumpAndSettle();
    expect(state.to?.name, 'Bedok');
    expect(tester.takeException(), isNull);
  });
  for (final tablet in [false, true]) {
    testWidgets('select, plan, inspect and restore a rail journey (tablet: $tablet)', (
      tester,
    ) async {
      final size = tablet ? const Size(1024, 768) : const Size(390, 800);
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final key = GlobalKey<MrtMapState>();
      final boundary = GlobalKey();
      await (FontLoader(
        'DMSans',
      )..addFont(rootBundle.load('assets/fonts/DMSans-Regular.ttf'))).load();
      await tester.pumpWidget(
        ChangeNotifierProvider(
          create: (_) => AppColors(),
          child: MaterialApp(
            theme: ThemeData(
              fontFamily: "DMSans",
              brightness: tablet ? Brightness.dark : Brightness.light,
            ),
            home: Scaffold(
              body: RepaintBoundary(
                key: boundary,
                child: MrtMapScreen(key: key, rail: rail, glass: tablet, onStreet: (_) {}),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final state = key.currentState!;
      Future<void> capture(String name) async {
        if (!const bool.fromEnvironment('RAIL_CAPTURE')) return;
        final box = boundary.currentContext!.findRenderObject() as RenderRepaintBoundary;
        await tester.runAsync(() async {
          final image = await box.toImage();
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          File('/tmp/rail-$name-$tablet.png').writeAsBytesSync(bytes!.buffer.asUint8List());
        });
      }

      await capture('initial');
      await tester.tapAt(size.center(Offset.zero));
      await tester.pumpAndSettle();
      expect(find.text('Dhoby Ghaut'), findsOneWidget);
      await capture('station');
      await tester.tap(find.text('From here'));
      await tester.pumpAndSettle();
      final orchard = rail.stations['Orchard']!;
      final target = state.diagram.screen(orchard.point, state.view, state.viewport);
      await tester.tapAt(target);
      await tester.pumpAndSettle();
      expect(state.journey!.stations.last, orchard);
      await capture('journey');
      state.showStation(rail.stations['Somerset']!);
      await tester.pumpAndSettle();
      expect(state.back(), isTrue);
      await tester.pumpAndSettle();
      expect(state.journey!.stations.last, orchard);
      // Back on the journey, the sheet fits its header again rather than the station's.
      expect(
        tester.getRect(find.byType(StationCodes).at(1)).bottom,
        lessThanOrEqualTo(size.height),
      );
      expect(tester.takeException(), isNull);
    });
  }
}
