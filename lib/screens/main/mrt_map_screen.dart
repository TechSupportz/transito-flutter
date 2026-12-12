import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:measure_size/measure_size.dart';
import 'package:provider/provider.dart';
import 'package:transito/global/services/location_service.dart';
import 'package:transito/models/app/app_colors.dart';
import 'package:transito/models/app/app_typography.dart';
import 'package:flutter/physics.dart';
import 'package:transito/rail/diagram.dart';
import 'package:transito/rail/motion.dart';
import 'package:transito/rail/network.dart';
import 'package:transito/widgets/common/app_symbol.dart';
import 'package:transito/widgets/common/sheet_handle.dart';
import 'package:transito/widgets/rail/rail_badge.dart';
import 'package:transito/widgets/rail/rail_schedule.dart';
import 'package:transito/widgets/rail/rail_timeline.dart';

part 'rail_panel.dart';

/// What the sheet shows. Kept while the sheet slides away, after the state it came from is gone.
typedef _Panel = ({
  Station? station,
  String? line,
  Station? from,
  Station? to,
  Journey? fast,
  Journey? few,
  bool preferFew,
});

/// The rail schematic shown in place of the street map on Search, with station details, line
/// stops and journeys in a bottom sheet that follows the bus route screen.
class MrtMapScreen extends StatefulWidget {
  const MrtMapScreen({
    super.key,
    required this.rail,
    required this.onStreet,
    this.onSelection,
    required this.glass,
  });
  final RailNetwork rail;
  final ValueChanged<Station> onStreet;

  /// Called with [MrtMapState.summary] when it changes, for the search bar above the map.
  final ValueChanged<String?>? onSelection;

  /// Whether the iOS Liquid Glass bar provides the location action.
  final bool glass;
  @override
  State<MrtMapScreen> createState() => MrtMapState();
}

class MrtMapState extends State<MrtMapScreen> with TickerProviderStateMixin {
  late final Diagram diagram = Diagram(widget.rail);
  RailNetwork get rail => widget.rail;

  static const curve = RailMotion.out;
  late final camera = AnimationController(vsync: this, duration: RailMotion.camera);
  late final reveal = AnimationController(vsync: this, duration: const Duration(milliseconds: 450));
  late final highlight = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 700),
  );
  late final emphasis = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 200),
  );
  late final pop = AnimationController(vsync: this, duration: const Duration(milliseconds: 200));

  /// Drives the sheet after a drag is released, carrying the finger's velocity.
  late final AnimationController _fling = AnimationController.unbounded(vsync: this)
    ..addListener(() {
      if (sheet.isAttached) sheet.jumpTo(_fling.value.clamp(_floor ?? _compact, _top));
    });
  late final _presence = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 380),
    reverseDuration: const Duration(milliseconds: 220),
  );
  late final _slide = CurvedAnimation(
    parent: _presence,
    curve: RailMotion.drawer,
    // Applied to the reversing animation, so the exit eases out in time.
    reverseCurve: Curves.easeInCubic,
  );
  final sheet = DraggableScrollableController();
  final _extent = ValueNotifier<double>(0);

  /// Bumped when a gesture moves [view], repainting the map without rebuilding the sheet.
  final _moved = ValueNotifier<int>(0);
  bool get reduced => MediaQuery.disableAnimationsOf(context);

  Station? selected, from, to, nearest;

  /// The selection before the current one, settling back onto the map as [pop] runs.
  Station? _settling;
  String? line;
  Journey? fast, few;
  bool preferFew = false;
  int _interaction = 0;
  Journey? get journey => preferFew ? few : fast;
  bool get planning => from != null || to != null;
  bool get panel => selected != null || line != null || planning;

  /// The sheet's content, which outlives [panel] while the sheet slides away.
  _Panel? _shown;
  _Panel get _current => (
    station: selected,
    line: line,
    from: from,
    to: to,
    fast: fast,
    few: few,
    preferFew: preferFew,
  );

  Size viewport = Size.zero;
  EdgeInsets _padding = EdgeInsets.zero;
  double _header = 220;
  double _compact = .35, _expanded = .85;

  /// The sheet's size when the header last grew past it, so the sheet can grow to fit instead
  /// of jumping.
  double? _floor;
  double _swapTurns = 0;
  late RailView view;
  late RailView _start, _end;
  late Offset _anchor;
  double _initialZoom = 1;
  final Map<String, List<Station>> _lineOrder = {};

  /// The last automatic framing, redone once the sheet knows its height. A gesture cancels it.
  VoidCallback? _framing;

  /// Whether [move] is redoing [_framing], so a flight under way bends to the new target.
  bool _reframing = false;

  bool get expanded => sheet.isAttached && sheet.size > _compact + .04;

  /// Zoomed out as far as it goes, the network is a little wider than the screen, so the city
  /// centre stays legible; any further and it shrinks into a stamp.
  double get _minZoom => math.max(.65, viewport.width / 250);

  /// How far the sheet opens: only to its header while there is nothing more to show.
  double get _top => _bodyOf(_shown) ? _expanded : _compact;

  /// Clear of the line chips and the map toggle beneath them.
  double get _topInset => _padding.top + 128;

  /// Room for iOS's floating glass tab bar above the bottom inset, which the platform doesn't
  /// report: the bar reaches 48pt above it, plus a little air.
  double get _bar => widget.glass ? 58 : 0;
  double get _panelPixels => panel ? _compact * viewport.height : 0;

  @override
  void initState() {
    super.initState();
    final fix = LocationService().recentPosition;
    if (fix != null) nearest = closest(fix.latitude, fix.longitude);
    view = (
      center: (nearest ?? rail.stations['Dhoby Ghaut'] ?? rail.stations.values.first).point,
      // Close enough that every stop shows its code pill, as printed.
      zoom: 4.5,
    );
    camera.addListener(() => view = _flight(_start, curve.transform(camera.value)));
    sheet.addListener(() {
      // The sheet also notifies while it is rebuilt with new bounds, which is too late for
      // widgets built before it, so they follow on the next frame.
      if (sheet.isAttached) {
        final size = sheet.size;
        if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _extent.value = size;
          });
        } else {
          _extent.value = size;
        }
      }
      // Once the sheet has grown to fit a taller header, the header's height is the minimum.
      if (_floor != null && sheet.isAttached && sheet.size >= _compact - .001) {
        _floor = null;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) setState(() {});
        });
      }
    });
  }

  Station closest(double lat, double lon) {
    double distance(Station s) =>
        math.pow(s.location.latitude - lat, 2).toDouble() + math.pow(s.location.longitude - lon, 2);
    return rail.stations.values.reduce((a, b) => distance(a) < distance(b) ? a : b);
  }

  @override
  void dispose() {
    for (final c in [camera, reveal, highlight, emphasis, pop, _presence, _fling]) {
      c.dispose();
    }
    _slide.dispose();
    sheet.dispose();
    _extent.dispose();
    _moved.dispose();
    diagram.dispose();
    super.dispose();
  }

  // Camera

  /// The view [t] of the way from [start] to [_end]. Zoom changes evenly on a log scale, and the
  /// centre keeps pace with it so the destination heads straight for its place on screen rather
  /// than swinging out first.
  RailView _flight(RailView start, double t) {
    final zoom = start.zoom * math.pow(_end.zoom / start.zoom, t);
    return (center: Offset.lerp(start.center, _end.center, _pace(start, zoom, t))!, zoom: zoom);
  }

  /// How far the centre has come at [zoom]: in step with the scale, or with [t] at one zoom.
  double _pace(RailView start, double zoom, double t) {
    final span = 1 / _end.zoom - 1 / start.zoom;
    return span.abs() < 1e-6 ? t : (1 / zoom - 1 / start.zoom) / span;
  }

  void move(Offset center, double zoom) {
    final target = (center: center, zoom: zoom.clamp(_minZoom, 16.0));
    if (reduced) {
      camera.stop();
      _end = target;
      setState(() => view = _end);
      return;
    }
    // Reframing mid-flight (the sheet's height just settled) bends the flight to the new target:
    // the start is solved so the view at this moment is unchanged, and the flight keeps its pace.
    final t = curve.transform(camera.value);
    if (_reframing && camera.isAnimating && t < .9) {
      final now = view;
      _end = target;
      final zoom0 = math.exp((math.log(now.zoom) - t * math.log(_end.zoom)) / (1 - t));
      final u = _pace((center: _end.center, zoom: zoom0), now.zoom, t);
      if (u < .9) {
        _start = (center: (now.center - _end.center * u) / (1 - u), zoom: zoom0);
        return;
      }
    }
    camera.stop();
    _start = view;
    _end = target;
    camera.forward(from: 0);
  }

  /// The part of the map not covered by the floating controls or the compact sheet.
  Rect get _clear => Rect.fromLTRB(
    40,
    _topInset + 16,
    viewport.width - 40,
    viewport.height - _panelPixels - 32,
  );

  /// Keeps [station] in view above the sheet, panning only when it is hidden or too small.
  void focus(Station station, {bool force = false}) {
    _framing = () => focus(station, force: force);
    final clear = _clear;
    final p = diagram.screen(station.point, view, viewport);
    if (!force && view.zoom >= 4 && clear.contains(p)) return;
    final zoom = math.max(view.zoom, 5.5);
    move(station.point + (viewport.center(Offset.zero) - clear.center) / zoom, zoom);
  }

  void fit(Iterable<Station> stops) {
    _framing = () => fit(stops);
    Rect rect = Rect.fromPoints(stops.first.point, stops.first.point);
    for (final s in stops) {
      rect = rect.expandToInclude(Rect.fromPoints(s.point, s.point));
    }
    // Leave room for names beside the end stations.
    final area = _clear;
    final clear = Rect.fromLTRB(area.left + 56, area.top + 28, area.right - 56, area.bottom - 20);
    final zoom = math
        .min(clear.width / math.max(rect.width, 1), clear.height / math.max(rect.height, 1))
        .clamp(_minZoom, 7.0);
    move(rect.center + (viewport.center(Offset.zero) - clear.center) / zoom, zoom);
  }

  // Sheet

  /// Moves the sheet to [size]. A [tap] snaps briskly; [follow] keeps pace with the header's
  /// resize (220ms ease-out, as in the panel), so the sheet's edge tracks its content.
  void _snap(double size, {bool tap = false, bool follow = false}) {
    if (!sheet.isAttached) return;
    _fling.stop();
    if (reduced) {
      sheet.jumpTo(size);
      return;
    }
    unawaited(
      sheet.animateTo(
        size,
        duration: follow ? RailMotion.swap : Duration(milliseconds: tap ? 320 : 350),
        curve: follow
            ? Curves.easeOutCubic
            : tap
            ? RailMotion.drawer
            : Curves.easeInOutCubicEmphasized,
      ),
    );
  }

  void toggleSheet() {
    if (_bodyOf(_shown)) _snap(expanded ? _compact : _expanded, tap: true);
  }

  void _onHeader(double height) {
    if (!mounted || (height - _header).abs() < .5) return;
    final wasCompact = !expanded;
    setState(() {
      _header = height;
      _layoutSheet();
      // Grow from the current size rather than jumping to the new minimum.
      if (sheet.isAttached && sheet.size < _compact) _floor = sheet.size;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (wasCompact) _snap(_compact, follow: true);
      _reframing = true;
      _framing?.call();
      _reframing = false;
    });
  }

  void _layoutSheet() {
    final height = math.max(1.0, viewport.height);
    // The body peeks below the header; under iOS's floating glass tab bar it peeks behind the
    // bar, and the header always stays above it.
    final peek = math.max(_bodyOf(_shown) ? 44.0 : 8.0, _bar);
    _expanded = ((height - _topInset) / height).clamp(.4, 1.0);
    _compact = ((_header + peek + _padding.bottom) / height).clamp(.15, _expanded - .05);
  }

  void _startDrag(DragStartDetails _) {
    if (!sheet.isAttached) return;
    _fling.stop();
    final scroll = _scroll;
    if (scroll != null && scroll.hasClients && scroll.position.isScrollingNotifier.value) {
      scroll.jumpTo(scroll.offset);
    }
  }

  void _drag(DragUpdateDetails d) {
    if (!sheet.isAttached) return;
    sheet.jumpTo(
      (sheet.size - sheet.pixelsToSize(d.primaryDelta ?? 0)).clamp(_floor ?? _compact, _top),
    );
  }

  void _settle(DragEndDetails d) {
    final velocity = d.primaryVelocity ?? 0;
    final expand = velocity.abs() > 500 ? velocity < 0 : sheet.size > (_compact + _expanded) / 2;
    _floor = null;
    final target = expand ? _top : _compact;
    if (reduced || !sheet.isAttached) return _snap(target);
    // A spring from the finger's speed, so the sheet doesn't stall at release.
    _fling.value = sheet.size;
    _fling.animateWith(
      SpringSimulation(RailMotion.sheet, sheet.size, target, sheet.pixelsToSize(-velocity)),
    );
  }

  ScrollController? _scroll;

  /// Applies a selection change and brings the sheet, highlights and camera along with it.
  void update(VoidCallback change) {
    _interaction++;
    final before = selected;
    final summaryBefore = summary;
    final shown = _shown == null ? null : _bodyKeyOf(_shown!);
    setState(change);
    if (summary != summaryBefore) widget.onSelection?.call(summary);
    if (panel && shown != _bodyKeyOf(_current)) {
      final scroll = _scroll;
      if (scroll != null && scroll.hasClients) scroll.jumpTo(0);
    }
    if (journey == null) reveal.stop();
    final target = journey != null || line != null ? 1.0 : 0.0;
    // Dimming is a colour change, so it fades even under reduced motion.
    emphasis.animateTo(target, curve: curve);
    if (selected != before) _settling = before;
    if (selected != null && selected != before) {
      if (reduced) {
        pop.value = 1;
      } else {
        pop.forward(from: 0);
      }
    }
    if (panel) {
      _shown = _current;
      if (_presence.status == AnimationStatus.reverse ||
          _presence.status == AnimationStatus.dismissed) {
        if (reduced) {
          _presence.value = 1;
        } else {
          _presence.forward();
        }
      }
      if (expanded) _snap(_compact);
    } else if (_presence.value > 0) {
      if (reduced) {
        _presence.value = 0;
        _shown = null;
      } else {
        _presence.reverse().whenCompleteOrCancel(() {
          if (mounted && !panel) setState(() => _shown = null);
        });
      }
    }
  }

  // Selection and journeys

  void clear() {
    _framing = null;
    update(() {
      selected = from = to = null;
      fast = few = null;
      line = null;
    });
  }

  /// Steps back one level for Android Back. Returns false when there is nothing to undo.
  bool back() {
    if (!panel) return false;
    if (expanded) {
      _snap(_compact);
    } else if (selected != null && planning) {
      closeStation();
    } else {
      clear();
    }
    return true;
  }

  void closeStation() {
    update(() => selected = null);
    if (journey != null) fit(journey!.stations);
  }

  Future<void> locate() async {
    final request = ++_interaction;
    final fix =
        LocationService().recentPosition ??
        await LocationService().getCurrentPosition(userInitiated: true);
    if (!mounted || request != _interaction || fix == null) return;
    nearest = closest(fix.latitude, fix.longitude);
    if (!planning) {
      showStation(nearest!);
    } else {
      setState(() {});
    }
    focus(nearest!, force: true);
    if (!reduced) highlight.forward(from: 0);
  }

  void showStation(Station station) {
    update(() {
      selected = station;
      line = null;
    });
    focus(station);
  }

  void showLine(String track) {
    update(() {
      selected = null;
      line = track;
    });
    fit(lineStations(track));
  }

  /// What the map shows, in a few words: a station, a line, or a journey's ends.
  String? get summary {
    if (selected != null) return selected!.name;
    if (line != null) return rail.names[line];
    if (from != null && to != null) return '${from!.name} → ${to!.name}';
    return (from ?? to)?.name;
  }

  void endpoints(Station? a, Station? b) {
    if (a != null && a == b) return;
    update(() {
      selected = null;
      line = null;
      from = a;
      to = b;
      if (a != null && b != null) {
        fast = rail.plan(a, b);
        few = rail.plan(a, b, fewest: true);
        preferFew = few!.legs.length < fast!.legs.length && few!.seconds <= fast!.seconds + 180;
      } else {
        fast = few = null;
        preferFew = false;
      }
    });
    if (journey != null) {
      fit(journey!.stations);
      if (reduced) {
        reveal.value = 1;
      } else {
        reveal.forward(from: 0);
      }
    } else if (a != null || b != null) {
      focus((a ?? b)!);
    }
  }

  void swap() {
    setState(() => _swapTurns += .5);
    endpoints(to, from);
  }

  void choose(Station station) {
    HapticFeedback.selectionClick();
    if (planning && journey == null && station != from && station != to) {
      endpoints(from ?? station, to ?? station);
    } else {
      showStation(station);
    }
  }

  void tap(Offset p) {
    camera.stop();
    final station = diagram.stationAt(p, view, viewport);
    if (station != null) {
      choose(station);
      return;
    }
    if (planning) {
      if (selected != null) closeStation();
      return;
    }
    final track = diagram.lineAt(p, view, viewport);
    if (track == null) {
      clear();
    } else {
      HapticFeedback.selectionClick();
      showLine(track);
    }
  }

  /// A line's stations in riding order: its longest single train, then any branch stations.
  List<Station> lineStations(String track) => _lineOrder.putIfAbsent(track, () {
    Leg? longest;
    for (final legs in rail.rides.values) {
      for (final leg in legs) {
        if (leg.line == track && leg.stops.length > (longest?.stops.length ?? 0)) longest = leg;
      }
    }
    final stations = {
      ...?longest?.stops,
      for (final e in rail.segments.where((e) => e.line == track)) ...[e.a, e.b],
    }.toList();
    // Numbered lines read in code order, e.g. CC1 to CC34; loops keep riding order.
    int? number(Station s) => int.tryParse(codeOn(s, track).replaceAll(RegExp(r'\D'), ''));
    if (stations.every((s) => number(s) != null)) {
      stations.sort((a, b) => number(a)!.compareTo(number(b)!));
    }
    return stations;
  });

  void _gesture(Offset p, double zoom) {
    final scale = zoom.clamp(_minZoom, 16.0);
    final center = _anchor - (p - viewport.center(Offset.zero)) / scale;
    view = (center: Offset(center.dx.clamp(30, 380), center.dy.clamp(75, 315)), zoom: scale);
    _moved.value++;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final colors = context.watch<AppColors>();
    _padding = MediaQuery.paddingOf(context);
    if (panel) _shown = _current;
    return ColoredBox(
      color: diagram.sea(scheme),
      child: LayoutBuilder(
        builder: (context, box) {
          viewport = box.biggest;
          _layoutSheet();
          return Stack(
            fit: StackFit.expand,
            children: [
              Listener(
                onPointerSignal: (event) {
                  if (event is PointerScrollEvent) {
                    camera.stop();
                    _framing = null;
                    _anchor =
                        view.center +
                        (event.localPosition - viewport.center(Offset.zero)) / view.zoom;
                    _gesture(
                      event.localPosition,
                      view.zoom * math.exp(-event.scrollDelta.dy / 500),
                    );
                  }
                },
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapUp: (d) => tap(d.localPosition),
                  onScaleStart: (d) {
                    camera.stop();
                    _framing = null;
                    _interaction++;
                    _initialZoom = view.zoom;
                    _anchor =
                        view.center +
                        (d.localFocalPoint - viewport.center(Offset.zero)) / _initialZoom;
                  },
                  onScaleUpdate: (d) => _gesture(d.localFocalPoint, _initialZoom * d.scale),
                  child: ClipRect(
                    child: RepaintBoundary(
                      child: AnimatedBuilder(
                        animation: Listenable.merge([
                          camera,
                          reveal,
                          highlight,
                          emphasis,
                          pop,
                          _moved,
                        ]),
                        builder: (context, _) => CustomPaint(
                          painter: DiagramPainter(
                            diagram: diagram,
                            view: view,
                            scheme: scheme,
                            onStation: choose,
                            originColor: colors.prettyGreen,
                            destinationColor: colors.sortaRed,
                            selected: selected,
                            from: from,
                            to: to,
                            line: line,
                            journey: journey,
                            reveal: curve.transform(reveal.value),
                            emphasis: emphasis.value,
                            pop: Curves.easeOutCubic.transform(pop.value),
                            settling: _settling,
                            nearest: nearest,
                            highlight: highlight.value,
                            fade: _padding.top > 0 ? _padding.top + 20 : 0,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              if (!widget.glass) _locateButton(),
              if (_shown != null) _sheet(context),
            ],
          );
        },
      ),
    );
  }

  /// The Material location action, riding above the compact sheet.
  Widget _locateButton() => AnimatedBuilder(
    animation: Listenable.merge([_slide, _extent]),
    builder: (context, child) {
      final sheetTop = _shown == null
          ? 0.0
          : math.min(_extent.value > 0 ? _extent.value : _compact, _compact + .04) *
                viewport.height *
                _slide.value;
      final hidden = _shown != null && _extent.value > _compact + .04;
      return Positioned(
        right: 16,
        bottom: 16 + math.max(_padding.bottom, sheetTop),
        child: IgnorePointer(
          ignoring: hidden,
          child: ExcludeSemantics(
            excluding: hidden,
            // Shrinks a little and fades, rather than collapsing to a point.
            child: AnimatedOpacity(
              opacity: hidden ? 0 : 1,
              duration: RailMotion.fade,
              curve: Curves.easeOutCubic,
              child: AnimatedScale(
                scale: hidden ? .9 : 1,
                duration: reduced ? Duration.zero : RailMotion.fade,
                curve: Curves.easeOutCubic,
                child: child,
              ),
            ),
          ),
        ),
      );
    },
    child: FloatingActionButton(
      heroTag: null,
      tooltip: 'Show nearest station',
      onPressed: () {
        HapticFeedback.lightImpact();
        locate();
      },
      child: const AppSymbol(Symbols.near_me_rounded, fill: true),
    ),
  );
}
