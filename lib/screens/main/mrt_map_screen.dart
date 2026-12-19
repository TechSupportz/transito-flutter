import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart' show SemanticsBinding;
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
import 'package:transito/widgets/rail/station_search_dialog.dart';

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
    this.clock,
  });
  final RailNetwork rail;
  final ValueChanged<Station> onStreet;

  /// Called with [MrtMapState.summary] when it changes, for the search bar above the map.
  final ValueChanged<String?>? onSelection;

  /// Whether the iOS Liquid Glass bar provides the location action.
  final bool glass;

  /// Optional SGT clock override for tests; defaults to [RailNetwork.now].
  final DateTime Function()? clock;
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

  /// Drives the sheet for both app-driven moves and post-drag springs, so rebuilding the sheet
  /// never strands an animation and any touch or new target cancels it at once.
  late final AnimationController _fling = AnimationController.unbounded(vsync: this)
    ..addListener(() {
      if (!sheet.isAttached) return;
      // A release from past an end springs back from there, rather than jumping to the end.
      final margin = _stretching ? sheet.pixelsToSize(stretch) : 0.0;
      sheet.jumpTo(_fling.value.clamp((_floor ?? _mini) - margin, _top + margin).clamp(0.0, 1.0));
    })
    ..addStatusListener((status) {
      if (status == AnimationStatus.completed && mounted) _setStretching(false);
    });

  /// Carries the map on after a flick, like the street map.
  late final AnimationController _inertia = AnimationController.unbounded(vsync: this)
    ..addListener(_coast)
    ..addStatusListener((status) {
      if (!_inertia.isAnimating) _syncSemanticsIfNeeded();
    });
  Offset _coastFrom = Offset.zero, _coastDirection = Offset.zero;

  /// Whether the current gesture has pinched, which ends without a fling.
  bool _pinched = false;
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
  late final Listenable _repaint = Listenable.merge([
    camera,
    reveal,
    highlight,
    emphasis,
    pop,
    _moved,
  ]);
  late final Listenable _sheetMotion = Listenable.merge([_slide, _extent]);
  static final _nonDigit = RegExp(r'\D');
  bool get reduced => MediaQuery.disableAnimationsOf(context);

  Station? selected, from, to, nearest;

  /// The selection before the current one, settling back onto the map as [pop] runs.
  Station? _settling;
  String? line;
  Journey? fast, few;
  bool preferFew = false;
  int _interaction = 0;
  Timer? _clockTimer;
  Journey? get journey => preferFew ? few : fast;
  bool get planning => from != null || to != null;
  bool get panel => selected != null || line != null || planning;

  DateTime _now() => (widget.clock ?? RailNetwork.now)();

  void _syncClockTimer() {
    if (journey != null) {
      _clockTimer ??= Timer.periodic(const Duration(minutes: 1), (_) {
        if (mounted) setState(() {});
      });
    } else {
      _clockTimer?.cancel();
      _clockTimer = null;
    }
  }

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

  /// The lowest stop for directions, showing only the journey's time and ends so the map has the
  /// screen. Equal to [_compact] for every other sheet.
  double _mini = .35;

  /// The height of the header's title row, which the [_mini] stop shows.
  double _title = 0;

  /// Whether the sheet rests at, or is heading for, [_mini].
  bool _wantMini = false;

  /// Whether [_snap] is moving the sheet, so the sheet's own snapping isn't read as a stop.
  bool _driving = false;
  int _drive = 0;
  List<double> _snapSizes = const [];
  bool get _hasMini => _mini < _compact - .001;
  bool get _atMini => _hasMini && _wantMini;

  /// The sheet's size when the header last grew past it, so the sheet can grow to fit instead
  /// of jumping.
  double? _floor;

  /// Where the handle drag would put the sheet without resistance, so the sheet can trail it
  /// past its ends.
  double _dragSize = 0;

  /// How far past its ends the handle can pull the sheet, and how much of the finger's travel
  /// beyond them it follows.
  static const stretch = 24.0;
  static const _elastic = .2;

  /// Whether the sheet's limits allow [stretch], only while the handle drags or returns it, so
  /// the content never stretches the sheet when it should scroll.
  bool _stretching = false;

  void _setStretching(bool value) {
    if (_stretching != value) setState(() => _stretching = value);
  }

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
    camera.addStatusListener((status) {
      if ((status == AnimationStatus.completed || status == AnimationStatus.dismissed) &&
          mounted &&
          SemanticsBinding.instance.semanticsEnabled) {
        setState(() {});
      }
    });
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
      // A drag of the body, which the sheet snaps itself, can leave it at the lowest stop.
      if (sheet.isAttached && !_driving && !_fling.isAnimating) {
        if (sheet.size <= _mini + .005) {
          _wantMini = _hasMini;
        } else if (sheet.size > _mini + .02) {
          _wantMini = false;
        }
      }
      if (_floor != null && sheet.isAttached && sheet.size >= _mini - .001) {
        _floor = null;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) setState(() {});
        });
      }
    });
  }

  Station closest(double lat, double lon) {
    double distance(Station s) {
      final dLat = s.location.latitude - lat;
      final dLon = s.location.longitude - lon;
      return dLat * dLat + dLon * dLon;
    }

    return rail.stations.values.reduce((a, b) => distance(a) < distance(b) ? a : b);
  }

  @override
  void dispose() {
    _clockTimer?.cancel();
    for (final c in [camera, reveal, highlight, emphasis, pop, _presence, _fling, _inertia]) {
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
    _inertia.stop();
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

  /// Pulls back around [station] far enough to read most names, so the other end of a journey
  /// is easy to find and tap.
  void overview(Station station) {
    _framing = () => overview(station);
    final clear = _clear;
    final zoom = math.max(_minZoom, math.min(view.zoom, 2.9));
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

  /// Moves the sheet to [size] with the drawer curve; [follow] keeps pace with the header's
  /// resize (220ms ease-out, as in the panel), so the sheet's edge tracks its content.
  void _snap(double size, {bool follow = false}) {
    if (!sheet.isAttached) return;
    _fling.stop();
    _wantMini = _hasMini && (size - _mini).abs() < .001;
    // An unpinned header scrolls with the body, so the title row is only in view from the top.
    final scroll = _scroll;
    if (_wantMini && scroll != null && scroll.hasClients && scroll.offset > 0) {
      scroll.jumpTo(0);
    }
    final drive = ++_drive;
    _driving = true;
    void arrived() {
      if (drive != _drive) return;
      _driving = false;
      if (mounted) _setStretching(false);
    }

    final target = size.clamp(_floor ?? _mini, _top).clamp(0.0, 1.0);
    if (reduced) {
      sheet.jumpTo(target);
      return arrived();
    }
    _fling.value = sheet.size;
    unawaited(
      _fling
          .animateTo(
            target,
            duration: follow ? RailMotion.swap : RailMotion.sheetMove,
            curve: follow ? Curves.easeOutCubic : RailMotion.drawer,
          )
          .whenComplete(arrived),
    );
  }

  void toggleSheet() {
    if (_bodyOf(_shown)) _snap(expanded || _atMini ? _compact : _expanded);
  }

  /// Lowers the sheet to its title row while the map is panned or zoomed, as the bus route
  /// sheet can rest, so the map has the screen.
  void _yieldToMap() {
    if (_hasMini && !_atMini && sheet.isAttached) _snap(_mini);
  }

  void _onTitle(double height) {
    if (!mounted || (height - _title).abs() < .5) return;
    final wasMini = _atMini;
    setState(() {
      _title = height;
      _layoutSheet();
    });
    if (wasMini) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _atMini) _snap(_mini, follow: true);
      });
    }
  }

  void _onHeader(double height) {
    if (!mounted || (height - _header).abs() < .5) return;
    final wasMini = _atMini;
    final wasCompact = !expanded && !wasMini;
    setState(() {
      _header = height;
      _layoutSheet();
      // Grow from the current size rather than jumping to the new minimum.
      if (sheet.isAttached && sheet.size < _mini) _floor = sheet.size;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (wasMini && _hasMini) {
        _snap(_mini, follow: true);
      } else if (wasCompact || wasMini) {
        _snap(_compact, follow: true);
      }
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
    // The handle, the title row, and a little air above the bottom inset, which on iOS already
    // includes the glass tab bar, as the navigator extends its body behind it.
    final mini = (48 + _title + 12 + _padding.bottom) / height;
    // Only directions are tall enough to need it; a station or line sheet is already short.
    final directions = _shown?.fast != null && _shown?.station == null && _shown?.line == null;
    _mini = directions && _title > 0 && mini < _compact - .05 ? mini : _compact;
    final snaps = _hasMini ? [_compact] : const <double>[];
    if (!listEquals(snaps, _snapSizes)) _snapSizes = snaps;
  }

  void _startDrag(DragStartDetails _) {
    if (!sheet.isAttached) return;
    final size = sheet.size;
    final low = _floor ?? _mini;
    // Invert the elastic scale when catching a stretched sheet so the first move doesn't jump.
    _dragSize = size > _top
        ? _top + (size - _top) / _elastic
        : size < low
        ? low - (low - size) / _elastic
        : size;
    _caught = false;
    _setStretching(true);
    _fling.stop();
    _drive++;
    _driving = false;
    final scroll = _scroll;
    if (scroll != null && scroll.hasClients && scroll.position.isScrollingNotifier.value) {
      scroll.jumpTo(scroll.offset);
    }
  }

  void _drag(DragUpdateDetails d) {
    if (!sheet.isAttached) return;
    _dragSize -= sheet.pixelsToSize(d.primaryDelta ?? 0);
    final low = _floor ?? _mini;
    final margin = sheet.pixelsToSize(stretch);
    // Past an end the sheet follows a fifth of the finger, so it resists rather than stopping.
    final size = _dragSize > _top
        ? _top + math.min((_dragSize - _top) * _elastic, margin)
        : _dragSize < low
        ? low - math.min((low - _dragSize) * _elastic, margin)
        : _dragSize;
    sheet.jumpTo(size.clamp(0.0, 1.0));
  }

  void _settle(DragEndDetails d) => _release(d.primaryVelocity ?? 0);

  /// Settles the sheet at a stop after a drag, carrying on at [velocity], in pixels per second
  /// downwards.
  void _release(double velocity) {
    if (!sheet.isAttached) return;
    final size = sheet.size;
    final stops = {_mini, _compact, _top}.toList()..sort();
    // Any release on the move goes on to the next stop its way; one held still settles at the
    // nearest.
    final target = velocity.abs() > 50
        ? velocity < 0
              ? stops.firstWhere((s) => s > size + .01, orElse: () => stops.last)
              : stops.lastWhere((s) => s < size - .01, orElse: () => stops.first)
        : stops.reduce((a, b) => (a - size).abs() <= (b - size).abs() ? a : b);
    _floor = null;
    if (reduced) {
      _snap(target);
      return _setStretching(false);
    }
    _wantMini = _hasMini && target == _mini;
    _drive++;
    _driving = false;
    // A spring from the finger's speed, so the sheet doesn't stall at release. Any faster than
    // the limit and the spring would overshoot the stop; past an end, don't carry outward speed
    // into the stretch cap.
    final speed = sheet.pixelsToSize(-velocity);
    final limit = RailMotion.sheetFrequency * (target - size).abs();
    final minSpeed = size < _mini ? 0.0 : -limit;
    final maxSpeed = size > _top ? 0.0 : limit;
    _fling.value = size;
    _fling.animateWith(
      SpringSimulation(
        RailMotion.sheet,
        size,
        target,
        speed.clamp(minSpeed, maxSpeed),
        tolerance: const Tolerance(distance: .0005, velocity: .005),
        snapToEnd: true,
      ),
    );
  }

  /// Pointers on the sheet, whether they are dragging its content, and whether a touch caught a
  /// move mid-flight.
  final _pointers = <int, VelocityTracker>{};
  bool _contentDragging = false;
  bool _caught = false;

  void _onSheetPointerDown(PointerDownEvent event) {
    final first = _pointers.isEmpty;
    if (first) {
      _contentDragging = false;
      _caught = _fling.isAnimating;
    }
    // A finger on the sheet catches any move under way so it stops under the finger at once.
    if (_fling.isAnimating) {
      _fling.stop();
      if (sheet.isAttached) _wantMini = _hasMini && sheet.size <= _mini + .005;
    }
    _drive++;
    _driving = false;
    // A first touch within the stops means no stretch is active or returning.
    if (first && sheet.isAttached && sheet.size >= _mini - .001 && sheet.size <= _top + .001) {
      _setStretching(false);
    }
    _pointers[event.pointer] = VelocityTracker.withKind(event.kind)
      ..addPosition(event.timeStamp, event.position);
  }

  void _onSheetPointerMove(PointerMoveEvent event) =>
      _pointers[event.pointer]?.addPosition(event.timeStamp, event.position);

  /// Settles a drag of the content as a handle drag does, in place of Flutter's snap, which
  /// moves at a constant speed and stops dead.
  void _onSheetPointerEnd(PointerEvent event) {
    final tracker = _pointers.remove(event.pointer);
    if (_pointers.isNotEmpty) return;
    final settle = _contentDragging || _caught;
    final velocity = _contentDragging && event is PointerUpEvent
        ? tracker?.getVelocity().pixelsPerSecond.dy ?? 0.0
        : 0.0;
    _contentDragging = false;
    _caught = false;
    if (!settle) return;
    // The content handles this event after the listener does, so take over once it has.
    scheduleMicrotask(() {
      if (!mounted ||
          !panel ||
          !sheet.isAttached ||
          _pointers.isNotEmpty ||
          _fling.isAnimating ||
          _driving) {
        return;
      }
      final size = sheet.size;
      // At a stop the drag only scrolled the content, which keeps its own momentum.
      if ({_mini, _compact, _top}.any((s) => (s - size).abs() < .0005)) {
        _setStretching(false);
        return;
      }
      _release(velocity);
    });
  }

  ScrollController? _scroll;

  /// Applies a selection change and brings the sheet, highlights and camera along with it.
  void update(VoidCallback change) {
    _interaction++;
    final before = selected;
    final wasMini = _atMini;
    final summaryBefore = summary;
    final shown = _shown == null ? null : _bodyKeyOf(_shown!);
    setState(change);
    if (summary != summaryBefore) widget.onSelection?.call(summary);
    if (panel && shown != _bodyKeyOf(_current)) {
      final scroll = _scroll;
      if (scroll != null && scroll.hasClients) scroll.jumpTo(0);
    }
    if (journey == null) reveal.stop();
    _syncClockTimer();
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
      final fresh = _shown == null;
      _shown = _current;
      // A freshly mounted sheet starts at compact without notifying, so clear stale state.
      if (fresh) {
        _wantMini = false;
        _stretching = false;
        _extent.value = 0;
      }
      if (_presence.status == AnimationStatus.reverse ||
          _presence.status == AnimationStatus.dismissed) {
        if (reduced) {
          _presence.value = 1;
        } else {
          _presence.forward();
        }
      }
      if (expanded || wasMini) _snap(_compact);
    } else if (_presence.value > 0) {
      if (reduced) {
        _presence.value = 0;
        _shown = null;
        _wantMini = false;
        _stretching = false;
        _extent.value = 0;
      } else {
        _presence.reverse().whenCompleteOrCancel(() {
          if (mounted && !panel) {
            setState(() {
              _shown = null;
              _wantMini = false;
              _stretching = false;
            });
            _extent.value = 0;
          }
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
        final now = _now();
        final fastTiming = rail.lastTrain(fast!, at: now);
        final fewTiming = rail.lastTrain(few!, at: now);
        if (few!.legs.length < fast!.legs.length &&
            fastTiming != null &&
            fewTiming != null &&
            fastTiming.isCatchable != fewTiming.isCatchable) {
          preferFew = fewTiming.isCatchable;
        } else {
          preferFew = few!.legs.length < fast!.legs.length && few!.seconds <= fast!.seconds + 180;
        }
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
      overview((a ?? b)!);
    }
  }

  /// Searches for a station by name or code to fill one end of the journey.
  void searchEndpoint({required bool origin}) {
    HapticFeedback.selectionClick();
    showDialog<void>(
      context: context,
      useSafeArea: false,
      builder: (context) => StationSearchDialog(
        rail: rail,
        lineStations: lineStations,
        hint: origin ? 'Search starting station...' : 'Search destination...',
        // Picking the other end's station swaps the two.
        onStation: (s) =>
            origin ? endpoints(s, s == to ? from : to) : endpoints(s == from ? to : from, s),
      ),
    );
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
    // A tap on a coasting map catches it, like a scroll view, without choosing anything.
    if (_inertia.isAnimating) {
      _inertia.stop();
      return;
    }
    final stopped = camera.isAnimating;
    camera.stop();
    final station = diagram.stationAt(p, view, viewport);
    if (station != null) {
      choose(station);
      return;
    }
    if (planning) {
      if (selected != null) {
        closeStation();
      } else if (stopped) {
        _syncSemanticsIfNeeded();
      }
      return;
    }
    final track = diagram.lineAt(p, view, viewport);
    if (track == null) {
      clear();
      if (stopped) _syncSemanticsIfNeeded();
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
    int? number(Station s) => int.tryParse(codeOn(s, track).replaceAll(_nonDigit, ''));
    if (stations.every((s) => number(s) != null)) {
      stations.sort((a, b) => number(a)!.compareTo(number(b)!));
    }
    return stations;
  });

  void _gesture(Offset p, double zoom) {
    final scale = zoom.clamp(_minZoom, 16.0);
    _place(_anchor - (p - viewport.center(Offset.zero)) / scale, scale);
  }

  /// Shows [center] at [zoom], kept over the network.
  void _place(Offset center, double zoom) {
    view = (center: Offset(center.dx.clamp(30, 380), center.dy.clamp(75, 315)), zoom: zoom);
    _moved.value++;
  }

  void _coast() => _place(_coastFrom - _coastDirection * _inertia.value, view.zoom);

  /// Lets a flicked pan carry on, as the street map does: a fast enough flick glides one screen
  /// width (its shorter side) further and settles, however hard it was thrown.
  void _flingMap(Velocity velocity) {
    final v = velocity.pixelsPerSecond;
    final speed = v.distance;
    if (_pinched || reduced || speed < 800) return _syncSemanticsIfNeeded();
    _coastFrom = view.center;
    _coastDirection = v / speed * viewport.shortestSide / view.zoom;
    _inertia
      ..value = 0
      ..animateWith(SpringSimulation(_glide, 0, 1, speed / 1000));
  }

  /// flutter_map's default fling spring, so both maps glide alike.
  static final _glide = SpringDescription.withDampingRatio(mass: 1, stiffness: 1000, ratio: 5);

  DiagramFrame _currentDiagramFrame() => (
    view: view,
    reveal: curve.transform(reveal.value),
    emphasis: emphasis.value,
    pop: Curves.easeOutCubic.transform(pop.value),
    highlight: highlight.value,
  );

  void _syncSemanticsIfNeeded() {
    if (mounted && SemanticsBinding.instance.semanticsEnabled) setState(() {});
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
                    _inertia.stop();
                    _framing = null;
                    _yieldToMap();
                    _anchor =
                        view.center +
                        (event.localPosition - viewport.center(Offset.zero)) / view.zoom;
                    _gesture(
                      event.localPosition,
                      view.zoom * math.exp(-event.scrollDelta.dy / 500),
                    );
                    _syncSemanticsIfNeeded();
                  }
                },
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapUp: (d) => tap(d.localPosition),
                  onScaleStart: (d) {
                    camera.stop();
                    _inertia.stop();
                    _pinched = d.pointerCount > 1;
                    _yieldToMap();
                    _framing = null;
                    _interaction++;
                    _initialZoom = view.zoom;
                    _anchor =
                        view.center +
                        (d.localFocalPoint - viewport.center(Offset.zero)) / _initialZoom;
                  },
                  onScaleUpdate: (d) {
                    if (d.pointerCount > 1) _pinched = true;
                    _gesture(d.localFocalPoint, _initialZoom * d.scale);
                  },
                  onScaleEnd: (d) => _flingMap(d.velocity),
                  child: ClipRect(
                    child: RepaintBoundary(
                      child: CustomPaint(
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
                          frame: _currentDiagramFrame,
                          repaint: _repaint,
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
    animation: _sheetMotion,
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
