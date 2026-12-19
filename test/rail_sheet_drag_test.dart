import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:transito/models/app/app_colors.dart';
import 'package:transito/rail/network.dart';
import 'package:transito/screens/main/mrt_map_screen.dart';
import 'package:transito/widgets/common/sheet_handle.dart';

Future<MrtMapState> _pumpMap(WidgetTester tester, RailNetwork rail) async {
  await tester.binding.setSurfaceSize(const Size(402, 874));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final key = GlobalKey<MrtMapState>();
  await tester.pumpWidget(
    ChangeNotifierProvider(
      create: (_) => AppColors(),
      child: MaterialApp(
        home: Scaffold(
          body: MediaQuery(
            data: const MediaQueryData(padding: EdgeInsets.only(top: 54, bottom: 83)),
            child: MrtMapScreen(key: key, rail: rail, glass: true, onStreet: (_) {}),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return key.currentState!;
}

/// The sheet's size each frame for [frames] frames.
Future<List<double>> _sample(WidgetTester tester, MrtMapState state, int frames) async {
  final sizes = <double>[];
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 16));
    sizes.add(state.sheet.size);
  }
  return sizes;
}

void main() {
  final rail = RailNetwork.decode(File('assets/mrt-v1.json.gz').readAsBytesSync());
  for (final journey in [false, true]) {
    testWidgets('only directions lower past the compact sheet (journey: $journey)', (
      tester,
    ) async {
      final state = await _pumpMap(tester, rail);
      if (journey) {
        state.endpoints(rail.stations['Kaki Bukit'], rail.stations['Botanic Gardens']);
      } else {
        state.showStation(rail.stations['Mountbatten']!);
      }
      await tester.pumpAndSettle();
      final compact = state.sheet.size;

      // A slow drag of the handle still carries on to the next stop down.
      await tester.fling(find.bySemanticsLabel('Expand details'), const Offset(0, 120), 300);
      await tester.pumpAndSettle();
      if (!journey) {
        expect(state.sheet.size, closeTo(compact, .001));
        return;
      }
      expect(state.sheet.size, lessThan(compact - .05));

      // The handle brings it back up, and panning the map lowers it again.
      state.toggleSheet();
      await tester.pumpAndSettle();
      expect(state.sheet.size, closeTo(compact, .001));
      await tester.dragFrom(const Offset(200, 200), const Offset(0, 60));
      await tester.pumpAndSettle();
      expect(state.sheet.size, lessThan(compact - .05));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a drag of the sheet content settles with a spring', (tester) async {
    final state = await _pumpMap(tester, rail);
    state.endpoints(rail.stations['Kaki Bukit'], rail.stations['Botanic Gardens']);
    await tester.pumpAndSettle();
    final compact = state.sheet.size;
    await tester.flingFrom(
      tester.getCenter(find.text('Botanic Gardens').first),
      const Offset(0, 140),
      400,
    );
    final sizes = await _sample(tester, state, 60);
    final steps = [
      for (var i = 0; i + 1 < sizes.length; i++)
        if ((sizes[i] - sizes[i + 1]).abs() > 1e-6) (sizes[i] - sizes[i + 1]).abs() * 874,
    ];
    // Flutter's snap keeps at least 1600 px/s, some 25px a frame, until it stops dead; a spring
    // slows to under a pixel a frame before it lands.
    expect(steps.reversed.skip(1).first, lessThan(2));
    await tester.pumpAndSettle();
    expect(state.sheet.size, lessThan(compact - .05));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a hard flick slows into its stop without passing it', (tester) async {
    final state = await _pumpMap(tester, rail);
    state.endpoints(rail.stations['Kaki Bukit'], rail.stations['Botanic Gardens']);
    await tester.pumpAndSettle();
    final compact = state.sheet.size;
    await tester.fling(find.bySemanticsLabel('Expand details'), const Offset(0, 60), 8000);
    final sizes = await _sample(tester, state, 40);
    for (var i = 1; i < sizes.length; i++) {
      expect(sizes[i], lessThanOrEqualTo(sizes[i - 1] + 1e-6), reason: 'frame $i moved back up');
    }
    // An overshoot below the lowest stop is cut off at it, so it would arrive at full speed.
    final steps = [
      for (var i = 0; i + 1 < sizes.length; i++)
        if (sizes[i] - sizes[i + 1] > 1e-6) (sizes[i] - sizes[i + 1]) * 874,
    ];
    expect(steps.reversed.skip(1).first, lessThan(2));
    expect(sizes.last, lessThan(compact - .05));
  });

  testWidgets('the handle stretches the sheet past its ends and springs back', (tester) async {
    final state = await _pumpMap(tester, rail);
    state.endpoints(rail.stations['Kaki Bukit'], rail.stations['Botanic Gardens']);
    await tester.pumpAndSettle();
    state.toggleSheet();
    await tester.pumpAndSettle();
    final top = state.sheet.size;
    final gesture = await tester.startGesture(
      tester.getCenter(find.bySemanticsLabel('Collapse details')),
    );
    for (var i = 0; i < 10; i++) {
      await gesture.moveBy(const Offset(0, -20));
      await tester.pump();
    }
    // A fifth of the 200px past the end, at most 24px.
    expect(state.sheet.size, greaterThan(top + 10 / 874));
    expect(state.sheet.size, lessThanOrEqualTo(top + 24 / 874 + 1e-6));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(state.sheet.size, closeTo(top, .001));

    // The content scrolls rather than stretching the sheet, checked while the finger is down.
    final scroll = tester.state<ScrollableState>(find.byType(Scrollable)).position;
    final content = await tester.startGesture(const Offset(200, 600));
    for (var i = 0; i < 6; i++) {
      await content.moveBy(const Offset(0, -20));
      await tester.pump();
    }
    expect(state.sheet.size, closeTo(top, .001));
    expect(scroll.pixels, greaterThan(20));
    await content.up();
    await tester.pumpAndSettle();
    expect(state.sheet.size, closeTo(top, .001));
    expect(tester.takeException(), isNull);
  });

  testWidgets('catching a moving sheet stops it under the finger and settles on release', (
    tester,
  ) async {
    final state = await _pumpMap(tester, rail);
    state.endpoints(rail.stations['Kaki Bukit'], rail.stations['Botanic Gardens']);
    await tester.pumpAndSettle();
    final compact = state.sheet.size;

    await tester.fling(find.bySemanticsLabel('Expand details'), const Offset(0, -100), 1200);
    await tester.pump(const Duration(milliseconds: 32));
    final caughtAt = state.sheet.size;
    expect(caughtAt, greaterThan(compact + .02));

    // Holding a finger on the sheet stops the flight immediately.
    final hold = await tester.startGesture(const Offset(200, 500));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(state.sheet.size, closeTo(caughtAt, 1e-4));
    }

    // Lifting without dragging settles the sheet to a stop rather than stranding it mid-air.
    await hold.up();
    await tester.pumpAndSettle();
    expect(
      (state.sheet.size - compact).abs() < .005 || state.expanded,
      isTrue,
      reason: 'sheet remained stranded at ${state.sheet.size}',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('grabbing the handle during an app-driven move cancels it without fighting', (
    tester,
  ) async {
    final state = await _pumpMap(tester, rail);
    state.endpoints(rail.stations['Kaki Bukit'], rail.stations['Botanic Gardens']);
    await tester.pumpAndSettle();

    // Start an app-driven lower to mini, then grab the handle mid-move so _startDrag triggers a rebuild.
    await tester.dragFrom(const Offset(200, 200), const Offset(0, 40));
    await tester.pump(const Duration(milliseconds: 32));
    final grab = await tester.startGesture(tester.getCenter(find.byType(SheetHandle)));
    // Cross touch slop to start the handle drag, then hold still for several frames.
    await grab.moveBy(const Offset(0, -25));
    await tester.pump();
    final heldAt = state.sheet.size;
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(state.sheet.size, closeTo(heldAt, 1e-4));
    }
    await grab.up();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('switching from a lowered journey to a station lands on the station compact height', (
    tester,
  ) async {
    final state = await _pumpMap(tester, rail);
    state.showStation(rail.stations['Mountbatten']!);
    await tester.pumpAndSettle();
    final stationCompact = state.sheet.size;

    state.endpoints(rail.stations['Kaki Bukit'], rail.stations['Botanic Gardens']);
    await tester.pumpAndSettle();
    await tester.dragFrom(const Offset(200, 200), const Offset(0, 60));
    await tester.pumpAndSettle();

    state.showStation(rail.stations['Mountbatten']!);
    await tester.pumpAndSettle();
    expect(state.sheet.size, closeTo(stationCompact, .005));
    expect(tester.takeException(), isNull);
  });

  testWidgets('reopening a journey after clearing a lowered sheet restores state and visibility', (
    tester,
  ) async {
    final state = await _pumpMap(tester, rail);
    state.endpoints(rail.stations['Kaki Bukit'], rail.stations['Botanic Gardens']);
    await tester.pumpAndSettle();
    final compact = state.sheet.size;

    // Lower to mini, clear the journey, then open it again.
    await tester.dragFrom(const Offset(200, 200), const Offset(0, 60));
    await tester.pumpAndSettle();
    expect(state.sheet.size, lessThan(compact - .05));

    state.clear();
    await tester.pumpAndSettle();

    state.endpoints(rail.stations['Kaki Bukit'], rail.stations['Botanic Gardens']);
    await tester.pumpAndSettle();
    expect(state.sheet.size, closeTo(compact, .005));

    // Detail content below the title row must be visible and interactive, not stuck faded out.
    final opacities = tester.widgetList<Opacity>(find.byType(Opacity));
    expect(opacities.every((o) => o.opacity == 1.0), isTrue);

    // Panning the map must lower the reopened journey to mini again.
    await tester.dragFrom(const Offset(200, 200), const Offset(0, 60));
    await tester.pumpAndSettle();
    expect(state.sheet.size, lessThan(compact - .05));
    expect(tester.takeException(), isNull);
  });

  testWidgets('an outward flick from the stretch cap starts returning at once', (tester) async {
    final state = await _pumpMap(tester, rail);
    state.endpoints(rail.stations['Kaki Bukit'], rail.stations['Botanic Gardens']);
    await tester.pumpAndSettle();
    state.toggleSheet();
    await tester.pumpAndSettle();
    final top = state.sheet.size;

    // Flicking upward from the stretch cap must start returning right away, not stall flat at 24pt.
    await tester.fling(find.bySemanticsLabel('Collapse details'), const Offset(0, -240), 2000);
    final stretched = state.sheet.size;
    expect(stretched, greaterThan(top + 15 / 874));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 32));
    expect(state.sheet.size, lessThan(stretched - 2 / 874));
    await tester.pumpAndSettle();
    expect(state.sheet.size, closeTo(top, .001));
    expect(tester.takeException(), isNull);
  });

  testWidgets('catching a stretched sheet by its handle does not jump on the first move', (
    tester,
  ) async {
    final state = await _pumpMap(tester, rail);
    state.endpoints(rail.stations['Kaki Bukit'], rail.stations['Botanic Gardens']);
    await tester.pumpAndSettle();
    state.toggleSheet();
    await tester.pumpAndSettle();
    final top = state.sheet.size;

    final pull = await tester.startGesture(
      tester.getCenter(find.bySemanticsLabel('Collapse details')),
    );
    for (var i = 0; i < 10; i++) {
      await pull.moveBy(const Offset(0, -20));
      await tester.pump();
    }
    await pull.up();
    await tester.pump(const Duration(milliseconds: 16));
    final midReturn = state.sheet.size;
    expect(midReturn, greaterThan(top + 12 / 874));

    final catchHandle = await tester.startGesture(
      tester.getCenter(find.bySemanticsLabel('Collapse details')),
    );
    await catchHandle.moveBy(const Offset(0, -20));
    await catchHandle.moveBy(const Offset(0, -2));
    await tester.pump();
    expect(state.sheet.size, greaterThanOrEqualTo(midReturn - 2 / 874));
    await catchHandle.up();
    await tester.pumpAndSettle();
    expect(state.sheet.size, closeTo(top, .001));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a second touch during a handle drag keeps rubber-band active', (tester) async {
    final state = await _pumpMap(tester, rail);
    state.endpoints(rail.stations['Kaki Bukit'], rail.stations['Botanic Gardens']);
    await tester.pumpAndSettle();
    state.toggleSheet();
    await tester.pumpAndSettle();
    final top = state.sheet.size;

    final handle = await tester.startGesture(
      tester.getCenter(find.bySemanticsLabel('Collapse details')),
    );
    // Start the handle drag while still within stops, then rest a second finger on the sheet.
    await handle.moveBy(const Offset(0, 20));
    await tester.pump();
    final second = await tester.startGesture(const Offset(200, 600), pointer: 2);
    await tester.pump();

    for (var i = 0; i < 10; i++) {
      await handle.moveBy(const Offset(0, -20));
      await tester.pump();
    }
    expect(state.sheet.size, greaterThan(top + 10 / 874));
    await second.up();
    await handle.up();
    await tester.pumpAndSettle();
    expect(state.sheet.size, closeTo(top, .001));
    expect(tester.takeException(), isNull);
  });

  testWidgets('interrupting a handle return leaves content scrolling rather than stretching', (
    tester,
  ) async {
    final state = await _pumpMap(tester, rail);
    state.endpoints(rail.stations['Kaki Bukit'], rail.stations['Botanic Gardens']);
    await tester.pumpAndSettle();
    state.toggleSheet();
    await tester.pumpAndSettle();
    final top = state.sheet.size;

    // Pull past the top, release, then immediately catch on content and drag back to top.
    final pull = await tester.startGesture(
      tester.getCenter(find.bySemanticsLabel('Collapse details')),
    );
    for (var i = 0; i < 10; i++) {
      await pull.moveBy(const Offset(0, -20));
      await tester.pump();
    }
    await pull.up();
    await tester.pump(const Duration(milliseconds: 16));
    expect(state.sheet.size, greaterThan(top + 10 / 874));

    // Pan the map while returning, canceling _fling via _snap(_mini), then reopen to top.
    await tester.dragFrom(const Offset(200, 100), const Offset(0, 60));
    await tester.pumpAndSettle();
    state.toggleSheet();
    await tester.pumpAndSettle();
    state.toggleSheet();
    await tester.pumpAndSettle();
    expect(state.sheet.size, closeTo(top, .001));

    // A quick single-frame content swipe up at top must scroll, not stretch.
    final content = await tester.startGesture(const Offset(200, 600));
    await content.moveBy(const Offset(0, -60));
    expect(state.sheet.size, closeTo(top, .001));
    await content.up();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('an app-driven move cancels a pending content-drag release', (tester) async {
    final state = await _pumpMap(tester, rail);
    state.endpoints(rail.stations['Kaki Bukit'], rail.stations['Botanic Gardens']);
    await tester.pumpAndSettle();
    final compact = state.sheet.size;
    await tester.dragFrom(const Offset(200, 200), const Offset(0, 60));
    await tester.pumpAndSettle();
    final mini = state.sheet.size;
    state.toggleSheet();
    await tester.pumpAndSettle();

    final drag = await tester.startGesture(
      tester.getCenter(find.text('Botanic Gardens').first),
      pointer: 1,
    );
    final halfGap = (compact - mini) * 874 / 2;
    await drag.moveBy(const Offset(0, 20));
    await tester.pump(const Duration(milliseconds: 16));
    await drag.moveBy(Offset(0, halfGap));
    await tester.pump(const Duration(milliseconds: 16));
    final mid = state.sheet.size;
    expect(mid, greaterThan(mini + .01));
    expect(mid, lessThan(compact - .01));

    // Release the content drag, then trigger an app-driven expand before the microtask runs.
    const up = PointerUpEvent(pointer: 1, position: Offset(200, 600));
    tester.binding.handlePointerEventForSource(up, source: TestBindingEventSource.test);
    state.toggleSheet();
    await tester.pumpAndSettle();
    expect(state.expanded, isTrue);
    expect(tester.takeException(), isNull);
  });
}
