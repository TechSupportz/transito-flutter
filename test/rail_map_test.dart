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
  testWidgets('journey directions show last-train warnings across service states', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var currentTime = DateTime.utc(2026, 12, 14, 14, 0);
    final key = GlobalKey<MrtMapState>();
    await tester.pumpWidget(
      ChangeNotifierProvider(
        create: (_) => AppColors(),
        child: MaterialApp(
          home: Scaffold(
            body: MediaQuery(
              data: const MediaQueryData(disableAnimations: true),
              child: MrtMapScreen(
                key: key,
                rail: rail,
                glass: false,
                clock: () => currentTime,
                onStreet: (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final state = key.currentState!;

    // Daytime: no warning shown.
    state.endpoints(rail.stations['Pasir Ris'], rail.stations['Changi Airport']);
    await tester.pumpAndSettle();
    expect(find.textContaining('Last train'), findsNothing);
    expect(find.textContaining("Won't make"), findsNothing);
    expect(find.textContaining("haven't started"), findsNothing);

    // Approaching origin last train (23:23:13 from Pasir Ris -> Tanah Merah -> Changi Airport).
    currentTime = DateTime.utc(2026, 12, 14, 23, 10);
    state.endpoints(rail.stations['Pasir Ris'], rail.stations['Changi Airport']);
    await tester.pumpAndSettle();
    expect(find.text('Last train in 14 min'), findsOneWidget);
    expect(find.textContaining('Leaves Pasir Ris at'), findsOneWidget);

    // Approaching transfer last train (Bedok -> Tanah Merah -> Changi Airport, cutoff 23:50:37).
    currentTime = DateTime.utc(2026, 12, 14, 23, 40);
    state.endpoints(rail.stations['Bedok'], rail.stations['Changi Airport']);
    await tester.pumpAndSettle();
    expect(find.text('Leave within 11 min for last transfer'), findsOneWidget);
    expect(find.textContaining('Last train at Tanah Merah leaves at'), findsOneWidget);

    // Missed connecting last train at Tanah Merah while Tuas Link is still running.
    currentTime = DateTime.utc(2026, 12, 14, 23, 0);
    state.endpoints(rail.stations['Tuas Link'], rail.stations['Changi Airport']);
    await tester.pumpAndSettle();
    expect(find.text("Won't make the last transfer"), findsOneWidget);
    expect(find.textContaining('Last train at Tanah Merah'), findsOneWidget);
    state.toggleSheet();
    await tester.pumpAndSettle();
    expect(find.textContaining("won't make this transfer"), findsOneWidget);

    // Origin last train has already passed.
    currentTime = DateTime.utc(2026, 12, 14, 23, 30);
    state.endpoints(rail.stations['Pasir Ris'], rail.stations['Changi Airport']);
    await tester.pumpAndSettle();
    expect(find.text('Last train has passed'), findsOneWidget);
    expect(find.textContaining('first train tomorrow at'), findsOneWidget);

    // Early morning before first trains start.
    currentTime = DateTime.utc(2026, 12, 15, 4, 30);
    state.endpoints(rail.stations['Pasir Ris'], rail.stations['Changi Airport']);
    await tester.pumpAndSettle();
    expect(find.text("Trains haven't started yet"), findsOneWidget);
    expect(find.textContaining('First train from Pasir Ris at'), findsOneWidget);

    expect(tester.takeException(), isNull);
  });
}
