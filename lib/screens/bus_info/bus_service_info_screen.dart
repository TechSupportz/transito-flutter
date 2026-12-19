import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/physics.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_skeleton_ui/flutter_skeleton_ui.dart';
import 'package:latlong2/latlong.dart' hide Path;
import 'package:measure_size/measure_size.dart';
import 'package:provider/provider.dart';
import 'package:transito/global/providers/common_provider.dart';
import 'package:transito/global/providers/quick_start_tour_provider.dart';
import 'package:transito/global/services/bus_arrival_service.dart';
import 'package:transito/global/services/transito_api_service.dart';
import 'package:transito/global/utils/bus_arrival_time.dart';
import 'package:transito/global/utils/route_timeline.dart';
import 'package:transito/global/utils/unpack_polyline.dart';
import 'package:transito/models/api/lta/arrival_info.dart';
import 'package:transito/models/api/transito/bus_routes.dart';
import 'package:transito/models/api/transito/bus_services.dart';
import 'package:transito/models/api/transito/bus_stops.dart';
import 'package:transito/models/app/app_colors.dart';
import 'package:transito/models/enums/bus_operator_enum.dart';
import 'package:transito/widgets/bus_info/bus_route_map.dart';
import 'package:transito/widgets/bus_info/bus_routes_list.dart';
import 'package:transito/widgets/bus_info/bus_service_route_header.dart';
import 'package:transito/widgets/common/error_text.dart';
import 'package:transito/widgets/common/sheet_handle.dart';

/// The heights the route sheet rests at: only its header, some of the stops, or all of them.
enum _SheetStop { compact, half, expanded }

class BusServiceInfoScreen extends StatefulWidget {
  const BusServiceInfoScreen({
    super.key,
    required this.serviceNo,
    this.originStopCode,
    this.destinationStopCode,
    this.currentStopCode,
    this.busService,
    this.initialNextBus,
  });

  final String serviceNo;
  final String? originStopCode;
  final String? destinationStopCode;
  final String? currentStopCode;
  final BusService? busService;
  final IndivArrivalInfo? initialNextBus;

  @override
  State<BusServiceInfoScreen> createState() => _BusServiceInfoScreenState();
}

class _BusServiceInfoScreenState extends State<BusServiceInfoScreen>
    with SingleTickerProviderStateMixin {
  final _drawer = DraggableScrollableController();
  final _map = BusRouteMapController();
  ScrollController? _routeScrollController;
  BusService? _service;
  List<List<LatLng>> _shapes = const [];
  List<ServiceInfo> _arrivalServices = const [];
  IndivArrivalInfo? _seededNextBus;
  DateTime? _lastArrivalUpdate;
  Timer? _arrivalTimer;

  /// Rebuilds once the last arrivals go stale, so a hanging request can't keep an old bus shown.
  Timer? _arrivalExpiryTimer;
  int _arrivalFetchGeneration = 0;

  /// The arrivals request in flight, which a new poll waits for so requests never overlap.
  Future<void>? _arrivalFetch;
  int _directionIndex = 0;
  int? _selectedStopIndex;
  int? _pendingScrollIndex;
  int? _lastScrollIndex;
  bool _loading = true;
  bool _loadFailed = false;
  int _requestGeneration = 0;
  double _headerHeight = 0;
  double _rowExtent = 72;
  double _actionsExtent = 0;

  /// How far the list shifts up when a selected row above the new selection collapses.
  double _pendingScrollCompensation = 0;

  /// Bumped by every reveal, direction change and user drag so stale reveal corrections give up.
  int _revealGeneration = 0;

  /// The height of the fade at the bottom of the header, which stops scroll under.
  static const _headerFade = 20.0;

  /// Each stop's size as a fraction of the screen. The compact size equals the half size when the
  /// header is too tall for a separate stop. Replaced only when a size changes, as a new list makes
  /// [DraggableScrollableSheet] snap again.
  List<double> _sheetSizes = const [0.4, 0.4, 1];
  List<double> _snapSizes = const [0.4];

  /// The stop the sheet is animating to, or null once it arrives or the user drags it.
  _SheetStop? _sheetTarget;

  /// Moves the sheet to a stop when a drag ends, carrying on at the finger's speed.
  late final AnimationController _settle;

  /// Critically damped, so the sheet slows into its stop without bouncing.
  static const _settleFrequency = 18.0;
  static final _settleSpring = SpringDescription.withDampingRatio(
    mass: 1,
    stiffness: _settleFrequency * _settleFrequency,
  );

  /// The iOS sheet curve and its length, for moves the app makes rather than a finger.
  static const _moveCurve = Cubic(0.32, 0.72, 0, 1);
  static const _moveDuration = Duration(milliseconds: 500);

  /// Pointers on the sheet, whether they are dragging its list, and whether a touch caught a move
  /// mid-flight.
  final _pointers = <int, VelocityTracker>{};
  bool _listDragging = false;
  bool _caught = false;

  /// Bumped by every programmatic move and drag, so an animation they replace can't act on arrival.
  int _sheetGeneration = 0;

  /// Whether the map is framed for the compact sheet rather than the half one. A notifier, as
  /// rebuilding the sheet while it animates stops Flutter from cancelling that animation.
  final _mapFramedForCompact = ValueNotifier(false);
  bool _mapFramingScheduled = false;
  bool _headerPinned = true;

  List<BusRouteInfo> get _routes {
    final routes = _service?.routes;
    return routes != null && _directionIndex < routes.length ? routes[_directionIndex] : const [];
  }

  List<LatLng> get _shape => _directionIndex < _shapes.length ? _shapes[_directionIndex] : const [];

  BusStop? get _currentStopOnActiveRoute {
    final code = widget.currentStopCode;
    if (code == null) return null;
    for (final stop in _routes) {
      if (stop.busStop.code == code) return stop.busStop;
    }
    return null;
  }

  static const _arrivalLifetime = Duration(seconds: 60);

  /// The next bus to arrive at the current stop on this direction, snapped onto the route line.
  ({LatLng location, IndivArrivalInfo arrival})? get _nextBus {
    final stopCode = widget.currentStopCode;
    final service = _service;
    final updatedAt = _lastArrivalUpdate;
    if (stopCode == null || service == null || _currentStopOnActiveRoute == null) return null;
    if (updatedAt == null) return null;
    final now = DateTime.now();
    if (now.difference(updatedAt) > _arrivalLifetime) return null;

    final allRoutes = service.routes ?? const [];
    // When the current stop appears in more than one direction (such as an interchange), match the
    // arrival's terminals so a departing bus isn't shown on the opposite direction.
    final sharedAcrossDirections =
        allRoutes.length > 1 &&
        allRoutes.where((route) => route.any((stop) => stop.busStop.code == stopCode)).length > 1;

    final sequences = <List<IndivArrivalInfo>>[
      for (final item in _arrivalServices)
        if (item.serviceNum == widget.serviceNo) [item.nextBus, item.nextBus2, item.nextBus3],
      if (_arrivalServices.isEmpty && _seededNextBus != null) [_seededNextBus!],
    ];

    for (final sequence in sequences) {
      for (final bus in sequence) {
        if (_hasDeparted(bus, now)) continue;
        if (sharedAcrossDirections) {
          final direction = _directionForArrival(
            service,
            originStopCode: bus.originCode,
            destinationStopCode: bus.destinationCode,
          );
          // An arrival whose terminals don't identify a direction may belong to either, so it
          // can't be shown, nor can a later bus be assumed to be the next one.
          if (direction == null) break;
          if (direction != _directionIndex) continue;
        }
        // Once we've found the next bus for this direction, don't fall through to nextBus2 if its
        // live position is unavailable—that would mislabel a later bus as the next one.
        if (!bus.isMonitored) break;
        final lat = bus.latitude;
        final lng = bus.longitude;
        if (!lat.isFinite ||
            !lng.isFinite ||
            lat < 1.1 ||
            lat > 1.5 ||
            lng < 103.6 ||
            lng > 104.1) {
          break;
        }
        final matched = _matchToShape(LatLng(lat, lng), _shape);
        if (matched != null) return (location: matched, arrival: bus);
        break;
      }
    }
    return null;
  }

  bool _hasDeparted(IndivArrivalInfo bus, DateTime now) {
    final arrival = parseBusArrivalTime(bus.estimatedArrival);
    return arrival != null && now.difference(arrival) > const Duration(seconds: 30);
  }

  /// Snaps [point] onto [shape] when within 60m, or returns null when [point] is more than 150m
  /// from the route shape (such as a bus still finishing the opposite direction or in a depot).
  LatLng? _matchToShape(LatLng point, List<LatLng> shape) {
    if (shape.length < 2) return point;
    const metresPerDegreeLat = 110574.0;
    final metresPerDegreeLng = 111320.0 * math.cos(point.latitudeInRad);

    var bestDistanceSquared = double.infinity;
    var bestPoint = point;

    for (var i = 0; i < shape.length - 1; i++) {
      final start = shape[i];
      final end = shape[i + 1];
      final endX = (end.longitude - start.longitude) * metresPerDegreeLng;
      final endY = (end.latitude - start.latitude) * metresPerDegreeLat;
      final busX = (point.longitude - start.longitude) * metresPerDegreeLng;
      final busY = (point.latitude - start.latitude) * metresPerDegreeLat;

      final lengthSquared = endX * endX + endY * endY;
      final t = lengthSquared == 0
          ? 0.0
          : ((busX * endX + busY * endY) / lengthSquared).clamp(0.0, 1.0);
      final offsetX = busX - t * endX;
      final offsetY = busY - t * endY;
      final distSquared = offsetX * offsetX + offsetY * offsetY;
      if (distSquared < bestDistanceSquared) {
        bestDistanceSquared = distSquared;
        bestPoint = LatLng(
          start.latitude + (end.latitude - start.latitude) * t,
          start.longitude + (end.longitude - start.longitude) * t,
        );
      }
    }

    if (bestDistanceSquared > 150 * 150) return null;
    return bestDistanceSquared <= 60 * 60 ? bestPoint : point;
  }

  /// The active direction's stops placed along its Route Shape, or null without a shape.
  RouteTimeline? get _timeline {
    final shape = _shape;
    final routes = _routes;
    if (_timelineKey case (
      final keyShape,
      final keyRoutes,
    ) when identical(keyShape, shape) && identical(keyRoutes, routes)) {
      return _cachedTimeline;
    }
    _timelineKey = (shape, routes);
    return _cachedTimeline = RouteTimeline.fromShape(shape, [
      for (final route in routes) LatLng(route.busStop.latitude, route.busStop.longitude),
    ]);
  }

  (List<LatLng>, List<BusRouteInfo>)? _timelineKey;
  RouteTimeline? _cachedTimeline;

  /// The index of the stop the next bus last passed on its way to the current stop.
  int? _lastStopPassedBy(({LatLng location, IndivArrivalInfo arrival}) nextBus) {
    final timeline = _timeline;
    if (timeline == null) return null;
    final arrival = nextBus.arrival;
    return timeline.lastStopPassedBy(
      visits: [
        for (var i = 0; i < _routes.length; i++)
          if (_routes[i].busStop.code == widget.currentStopCode) i,
      ],
      // transito-server always reports the first visit for NUS arrivals
      visitNumber: _service?.operator == BusOperator.NUS ? null : arrival.visitNumber,
      // The marker's position is snapped onto the nearest pass of the shape, which may be a
      // different visit's stretch, so match the bus's own position.
      bus: LatLng(arrival.latitude, arrival.longitude),
    );
  }

  double _sizeOf(_SheetStop stop) => _sheetSizes[stop.index];

  /// How far the sheet is between half (0) and expanded (1).
  double get _sheetProgress {
    final half = _sizeOf(_SheetStop.half);
    final expanded = _sizeOf(_SheetStop.expanded);
    if (!_drawer.isAttached || expanded <= half) return 0;
    return ((_drawer.size - half) / (expanded - half)).clamp(0.0, 1.0);
  }

  bool get _isExpanded => _drawer.isAttached && _drawer.size >= _sizeOf(_SheetStop.expanded) - 0.02;

  /// Hides the stops as the sheet reaches its compact size, so no row shows below the header.
  double get _stopListOpacity {
    final compact = _sizeOf(_SheetStop.compact);
    final half = _sizeOf(_SheetStop.half);
    if (!_drawer.isAttached || half <= compact) return 1;
    return ((_drawer.size - compact) / math.min(0.08, half - compact)).clamp(0.0, 1.0);
  }

  @override
  void initState() {
    super.initState();
    _map.addListener(_onCameraRequest);
    _drawer.addListener(_onSheetMoved);
    // Created here, as a late initialiser could first run in dispose, when no ticker can be made
    _settle = AnimationController.unbounded(vsync: this);
    _settle.addListener(() {
      if (_drawer.isAttached) _drawer.jumpTo(_settle.value.clamp(0.0, 1.0));
    });
    _service = widget.busService;
    if (widget.initialNextBus case final nextBus?) {
      _seededNextBus = nextBus;
      _lastArrivalUpdate = DateTime.now();
      _scheduleArrivalExpiry();
    }
    if (_service != null) _directionIndex = _initialDirection(_service!);
    unawaited(_loadService());
  }

  int _initialDirection(BusService service) =>
      _directionForArrival(
        service,
        originStopCode: widget.originStopCode,
        destinationStopCode: widget.destinationStopCode,
      ) ??
      0;

  /// Returns the direction index that [originStopCode] and [destinationStopCode] identify, or null
  /// when they don't disambiguate a direction (such as a short-working trip with mid-route stops).
  int? _directionForArrival(
    BusService service, {
    String? originStopCode,
    String? destinationStopCode,
  }) {
    if (service.isLoopService || service.isSingleRoute || service.interchanges.length < 2) return 0;
    final first = service.interchanges[0].code;
    final second = service.interchanges[1].code;
    if (originStopCode == second || destinationStopCode == first) return 1;
    if (originStopCode == first || destinationStopCode == second) return 0;

    final routes = service.routes;
    if (routes != null &&
        originStopCode != null &&
        originStopCode.isNotEmpty &&
        destinationStopCode != null &&
        destinationStopCode.isNotEmpty) {
      final matches = <int>[
        for (var i = 0; i < routes.length; i++)
          if (_hasOrderedStops(routes[i], originStopCode, destinationStopCode)) i,
      ];
      if (matches.length == 1) return matches.single;
    }
    return null;
  }

  bool _hasOrderedStops(List<BusRouteInfo> route, String fromCode, String toCode) {
    final fromIndex = route.indexWhere((stop) => stop.busStop.code == fromCode);
    if (fromIndex < 0) return false;
    final toIndex = route.lastIndexWhere((stop) => stop.busStop.code == toCode);
    return toIndex > fromIndex;
  }

  Future<void> _loadService() async {
    final generation = ++_requestGeneration;
    setState(() {
      _loading = true;
      _loadFailed = false;
    });
    try {
      final service = await TransitoApiService().getBusService(
        widget.serviceNo,
        includeRoutes: true,
      );
      if (!mounted || generation != _requestGeneration) return;
      final shapes = [
        for (final polyline in service.routePolylines ?? <String?>[]) _decodeShape(polyline),
      ];
      setState(() {
        if (_service == null) _directionIndex = _initialDirection(service);
        if (_directionIndex >= (service.routes?.length ?? 0)) _directionIndex = 0;
        _service = service;
        _shapes = shapes;
        _loading = false;
        _selectedStopIndex = null;
        _queueOriginScroll();
      });
      _scheduleListScroll();
      _syncArrivalPolling(generation);
    } catch (error) {
      if (!mounted || generation != _requestGeneration) return;
      setState(() {
        _loading = false;
        _loadFailed = true;
      });
    }
  }

  void _syncArrivalPolling(int generation) {
    _arrivalTimer?.cancel();
    _arrivalTimer = null;
    final poll = ++_arrivalFetchGeneration;
    if (_currentStopOnActiveRoute == null) return;
    unawaited(_pollNextBus(generation, poll));
  }

  /// Fetches arrivals, then schedules the next fetch 20 seconds after this one finishes, so only one
  /// request is ever in flight and a slow response is never discarded by the next. A poll started
  /// by a direction change waits for the previous direction's request to finish first.
  Future<void> _pollNextBus(int generation, int poll) async {
    if (!mounted || poll != _arrivalFetchGeneration) return;
    final previous = _arrivalFetch;
    if (previous != null) await previous;
    if (!mounted || poll != _arrivalFetchGeneration) return;
    // Checked after waiting, as another route may have covered this one meanwhile
    if (ModalRoute.of(context)?.isCurrent != false) {
      final fetch = _arrivalFetch = _fetchNextBus(generation, poll);
      try {
        await fetch;
      } finally {
        if (identical(_arrivalFetch, fetch)) _arrivalFetch = null;
      }
    }
    if (!mounted || poll != _arrivalFetchGeneration) return;
    _arrivalTimer = Timer(
      const Duration(seconds: 20),
      () => unawaited(_pollNextBus(generation, poll)),
    );
  }

  void _scheduleArrivalExpiry() {
    _arrivalExpiryTimer?.cancel();
    _arrivalExpiryTimer = Timer(_arrivalLifetime + const Duration(seconds: 1), () {
      if (mounted) setState(() {});
    });
  }

  Future<void> _fetchNextBus(int generation, int poll) async {
    final stop = _currentStopOnActiveRoute;
    final service = _service;
    if (stop == null || service == null) return;

    final BusStopProviderSources? sources;
    if (service.operator == BusOperator.NUS) {
      final nusCode = stop.sources?.nus;
      if (nusCode == null || nusCode.isEmpty) return;
      sources = BusStopProviderSources(nus: nusCode);
    } else if (service.operator != BusOperator.NA) {
      final ltaCode = stop.sources?.lta;
      sources = BusStopProviderSources(
        lta: ltaCode != null && ltaCode.isNotEmpty ? ltaCode : stop.code,
      );
    } else {
      sources = stop.sources;
    }

    try {
      // Polling waits for each request; the API services abort and report one that hangs
      final info = await BusArrivalService().getBusArrival(stop.code, sources: sources);
      if (!mounted || generation != _requestGeneration || poll != _arrivalFetchGeneration) {
        return;
      }
      setState(() {
        _arrivalServices = info.services;
        _seededNextBus = null;
        _lastArrivalUpdate = DateTime.now();
      });
      _scheduleArrivalExpiry();
    } catch (error) {
      // The last arrivals stay shown until they expire.
      if (kDebugMode) {
        debugPrint('Could not fetch next bus location for ${widget.serviceNo}: $error');
      }
    }
  }

  List<LatLng> _decodeShape(String? polyline) {
    if (polyline == null || polyline.isEmpty) return const [];
    try {
      final points = decodePolyline(polyline).unpackPolyline();
      if (points.length < 2 ||
          points.any(
            (point) =>
                !point.latitude.isFinite ||
                !point.longitude.isFinite ||
                point.latitude.abs() > 90 ||
                point.longitude.abs() > 180,
          )) {
        return const [];
      }
      return points;
    } catch (error) {
      // Geometry is optional. A bad shape must not prevent the stop list from loading.
      if (kDebugMode) debugPrint('Could not decode route shape for ${widget.serviceNo}: $error');
      return const [];
    }
  }

  void _queueOriginScroll() {
    final index = _routes.indexWhere((route) => route.busStop.code == widget.currentStopCode);
    _pendingScrollIndex = index < 0 ? 0 : index;
  }

  void _scheduleListScroll() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _pendingScrollIndex == null || _routeScrollController?.hasClients != true) {
        return;
      }
      final controller = _routeScrollController!;
      final index = _pendingScrollIndex!;
      _pendingScrollIndex = null;
      final compensation = _pendingScrollCompensation;
      _pendingScrollCompensation = 0;
      // Keep the visible rows still when the previous selection above collapsed this frame.
      if (compensation > 0) {
        controller.jumpTo(
          (controller.offset - compensation).clamp(0.0, controller.position.maxScrollExtent),
        );
      }
      _lastScrollIndex = index;
      final generation = ++_revealGeneration;
      unawaited(
        controller
            .animateTo(
              _listOffsetOf(index).clamp(0.0, controller.position.maxScrollExtent),
              duration: const Duration(milliseconds: 350),
              curve: Curves.easeInOutCubicEmphasized,
            )
            .then((_) => _settleReveal(index, generation)),
      );
    });
  }

  /// Corrects the reveal once the sheet and the selected row have reached their final sizes,
  /// which the first animation can't know, e.g. selecting the last stop from an expanded sheet.
  /// Skipped if a newer reveal, a direction change, or a user drag has happened since.
  Future<void> _settleReveal(int index, int generation) async {
    await Future<void>.delayed(const Duration(milliseconds: 120));
    final controller = _routeScrollController;
    if (!mounted || generation != _revealGeneration || controller?.hasClients != true) return;
    final target = _listOffsetOf(index).clamp(0.0, controller!.position.maxScrollExtent);
    if ((target - controller.offset).abs() <= 1) return;
    await controller.animateTo(
      target,
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOutCubic,
    );
  }

  // Not a setState: only the next selection's scroll compensation reads it.
  void _onActionsExtentChanged(double extent) => _actionsExtent = extent;

  /// Scroll offset that puts unselected-height row [index] just below the header.
  /// A pinned header overlaps the list, so no header height is added in that case.
  double _listOffsetOf(int index) => index * _rowExtent + (_headerPinned ? 0 : _headerHeight);

  void _onRowExtentChanged(double extent) {
    if (!mounted || extent <= 0 || (extent - _rowExtent).abs() < 0.5) return;
    setState(() => _rowExtent = extent);
    // The first scroll can run before any row has been measured; retarget it.
    _pendingScrollIndex ??= _lastScrollIndex;
    if (_pendingScrollIndex != null) _scheduleListScroll();
  }

  void _selectStop(int index, {bool focusMap = false}) {
    final stop = _routes[index].busStop;
    // The previous selection collapses at once. Only the part of its actions already scrolled
    // past the top of the list shifts the visible rows, so compensate for just that part.
    final previous = _selectedStopIndex;
    final controller = _routeScrollController;
    if (previous != null && previous != index && controller?.hasClients == true) {
      final actionsTop = _listOffsetOf(previous) + _rowExtent;
      _pendingScrollCompensation = (controller!.offset - actionsTop).clamp(0.0, _actionsExtent);
    }
    setState(() {
      _selectedStopIndex = index;
      _pendingScrollIndex = index;
    });
    _scheduleListScroll();
    if (focusMap) _map.focusStop(LatLng(stop.latitude, stop.longitude));
  }

  /// Selecting a stop always shows it on the map; its row then offers the stop's actions.
  void _tapStopCard(BusStop stop, {int? index}) {
    if (_isExpanded) _animateSheet(_SheetStop.half);
    final routeIndex = index ?? _routes.indexWhere((route) => route.busStop.code == stop.code);
    if (routeIndex >= 0) {
      _selectStop(routeIndex, focusMap: true);
    } else {
      setState(() => _selectedStopIndex = null);
      _map.focusStop(LatLng(stop.latitude, stop.longitude));
    }
  }

  void _switchDirection() {
    final routeCount = _service?.routes?.length ?? 0;
    if (routeCount < 2) return;
    _collapseForOverview();
    _revealGeneration++;
    _pendingScrollCompensation = 0;
    setState(() {
      _directionIndex = (_directionIndex + 1) % routeCount;
      _selectedStopIndex = null;
      _queueOriginScroll();
    });
    _scheduleListScroll();
    _syncArrivalPolling(_requestGeneration);
  }

  /// Camera targets are framed above the half or compact sheet, so an expanded sheet would cover them.
  void _collapseForOverview() {
    if (_isExpanded) _animateSheet(_SheetStop.half);
  }

  /// Lowers the sheet to its compact stop while the map is panned or zoomed, so the map has the
  /// screen.
  void _yieldToMap() {
    final compact = _sizeOf(_SheetStop.compact);
    if (!_drawer.isAttached || compact >= _sizeOf(_SheetStop.half)) return;
    if (_sheetTarget == _SheetStop.compact || _drawer.size <= compact + 0.005) return;
    _animateSheet(_SheetStop.compact);
  }

  void _onCameraRequest() {
    if (_map.focus == null) _collapseForOverview();
  }

  void _animateSheet(_SheetStop stop) {
    if (!_drawer.isAttached) return;
    _settle.stop();
    _sheetTarget = stop;
    final generation = ++_sheetGeneration;
    _settle.value = _drawer.size;
    unawaited(
      _settle
          .animateTo(
            _sizeOf(stop),
            duration: _moveDuration,
            curve: _moveCurve,
          )
          .then((_) => _onSheetArrived(stop, generation)),
    );
  }

  void _onSheetArrived(_SheetStop stop, int generation) {
    if (!mounted || generation != _sheetGeneration) return;
    _sheetTarget = null;
    // The stop's size can change on the way, such as when a new direction's header is taller
    if (_drawer.isAttached && (_drawer.size - _sizeOf(stop)).abs() > 0.0005) _animateSheet(stop);
  }

  /// Reframes the map once the sheet reaches the compact or half size, not while it moves between.
  void _onSheetMoved() {
    if (_mapFramingScheduled) return;
    _mapFramingScheduled = true;
    // The sheet can also report a size while it is being laid out, when nothing may rebuild
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        _mapFramingScheduled = false;
        if (!mounted || !_drawer.isAttached) return;
        if (_drawer.size >= _sizeOf(_SheetStop.half) - 0.005) {
          _mapFramedForCompact.value = false;
        } else if (_drawer.size <= _sizeOf(_SheetStop.compact) + 0.005) {
          _mapFramedForCompact.value = true;
        }
      })
      ..ensureVisualUpdate();
  }

  /// Applies new stop sizes, such as after the header's height changes, keeping a resting sheet at
  /// its stop. A moving sheet corrects itself once it arrives, as Flutter can't cancel an animation
  /// that started before the sizes changed.
  void _updateSheetSizes(List<double> sizes) {
    if (listEquals(sizes, _sheetSizes)) return;
    _SheetStop? resting;
    if (_sheetTarget == null && _drawer.isAttached) {
      // Half comes first, as it is the stop that counts when the compact one shares its size
      for (final stop in const [_SheetStop.half, _SheetStop.compact, _SheetStop.expanded]) {
        if ((_drawer.size - _sizeOf(stop)).abs() < 0.005) {
          resting = stop;
          break;
        }
      }
    }
    _sheetSizes = sizes;
    final half = sizes[_SheetStop.half.index];
    if (_snapSizes.single != half) _snapSizes = [half];
    _onSheetMoved();
    if (resting == null) return;
    final stop = resting;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_drawer.isAttached || _sheetTarget != null) return;
      if ((_drawer.size - _sizeOf(stop)).abs() > 0.0005) _drawer.jumpTo(_sizeOf(stop));
    });
  }

  @override
  void dispose() {
    _arrivalTimer?.cancel();
    _arrivalExpiryTimer?.cancel();
    _settle.dispose();
    _mapFramedForCompact.dispose();
    _drawer.dispose();
    _map
      ..removeListener(_onCameraRequest)
      ..dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isTablet = context.select<CommonProvider, bool>((provider) => provider.isTablet);
    final scheme = Theme.of(context).colorScheme;
    final padding = MediaQuery.paddingOf(context);
    // Status bar plus the row of floating controls; the expanded sheet stops below it.
    final topInset = padding.top + 8 + 48 + 8;
    final nextBus = _nextBus;
    return Scaffold(
      resizeToAvoidBottomInset: false,
      body: LayoutBuilder(
        builder: (context, constraints) {
          final height = math.max(1.0, constraints.maxHeight);
          final expanded = ((height - topInset) / height).clamp(0.5, 1.0);
          _headerPinned = _headerHeight <= expanded * height / 2;
          final half = math
              .max(0.6, (_headerHeight + _rowExtent + padding.bottom + 8) / height)
              .clamp(0.2, expanded - 0.05);
          final headerOnly = (_headerHeight - _headerFade + math.max(padding.bottom, 8)) / height;
          // An unpinned header scrolls away, so a sheet of its height might not show it
          final hasCompact = _headerPinned && _headerHeight > 0 && headerOnly < half - 0.05;
          _updateSheetSizes([hasCompact ? headerOnly : half, half, expanded]);
          return Stack(
            key: QuickStartTargetScope.keyOf(context, QuickStartTarget.serviceInfoPage),
            children: [
              Positioned.fill(
                child: ValueListenableBuilder(
                  valueListenable: _mapFramedForCompact,
                  builder: (context, framedForCompact, _) => BusRouteMap(
                    controller: _map,
                    routes: _routes,
                    shape: _shape,
                    panelHeight:
                        _sizeOf(framedForCompact ? _SheetStop.compact : _SheetStop.half) * height,
                    topInset: topInset,
                    routeColor: _routeColor(context.watch<AppColors>()),
                    onStopTap: _selectStop,
                    onGesture: _yieldToMap,
                    selectedStopIndex: _selectedStopIndex,
                    currentStopCode: widget.currentStopCode,
                    busLocation: nextBus?.location,
                  ),
                ),
              ),
              Positioned(
                top: padding.top + 8,
                left: 16,
                child: IconButton.filledTonal(
                  key: QuickStartTargetScope.keyOf(context, QuickStartTarget.serviceInfoBack),
                  tooltip: MaterialLocalizations.of(context).backButtonTooltip,
                  style: IconButton.styleFrom(
                    backgroundColor: scheme.surfaceContainerHighest,
                    foregroundColor: scheme.onSurface,
                    elevation: 4,
                    minimumSize: const Size.square(48),
                  ),
                  onPressed: () {
                    QuickStartTargetScope.activate(context, QuickStartTarget.serviceInfoBack);
                    Navigator.of(context).maybePop();
                  },
                  icon: const BackButtonIcon(),
                ),
              ),
              Align(
                alignment: Alignment.bottomCenter,
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: isTablet ? 640 : double.infinity),
                  child: DraggableScrollableSheet(
                    controller: _drawer,
                    snap: true,
                    snapSizes: _snapSizes,
                    minChildSize: _sizeOf(_SheetStop.compact),
                    initialChildSize: _sizeOf(_SheetStop.half),
                    maxChildSize: _sizeOf(_SheetStop.expanded),
                    builder: (context, scrollController) {
                      _routeScrollController = scrollController;
                      // Dragging a pinned header always moves the sheet. Otherwise, once the list
                      // has scrolled to a stop, upward swipes would scroll it instead of expanding.
                      // An unpinned header must scroll away, so only its handle drags the sheet.
                      final header = GestureDetector(
                        onVerticalDragStart: _headerPinned ? _startSheetDrag : null,
                        onVerticalDragUpdate: _headerPinned ? _dragSheet : null,
                        onVerticalDragEnd: _headerPinned ? _settleSheet : null,
                        child: MeasureSize(
                          onChange: (size) {
                            if (mounted && (size.height - _headerHeight).abs() > 0.5) {
                              setState(() => _headerHeight = size.height);
                            }
                          },
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              ColoredBox(
                                color: scheme.surfaceContainerLow,
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment: CrossAxisAlignment.stretch,
                                  children: [
                                    _buildHandle(),
                                    BusServiceRouteHeader(
                                      serviceNo: widget.serviceNo,
                                      service: _service,
                                      routes: _routes,
                                      directionIndex: _directionIndex,
                                      onStopTap: _tapStopCard,
                                      onSwitchDirection: (_service?.routes?.length ?? 0) > 1
                                          ? _switchDirection
                                          : null,
                                    ),
                                    // Marks the start of the stops, so it fades with them.
                                    ListenableBuilder(
                                      listenable: _drawer,
                                      builder: (context, child) =>
                                          Opacity(opacity: _stopListOpacity, child: child),
                                      child: Divider(
                                        height: 1,
                                        indent: 16,
                                        endIndent: 16,
                                        color: scheme.outlineVariant.withValues(alpha: 0.5),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              // An inset divider marks where the header ends, and stops scrolling
                              // under it fade out rather than meeting a hard edge. The solid top
                              // hides the tail of the row above a revealed stop.
                              IgnorePointer(
                                child: Container(
                                  height: _headerFade,
                                  decoration: BoxDecoration(
                                    gradient: LinearGradient(
                                      begin: Alignment.topCenter,
                                      end: Alignment.bottomCenter,
                                      stops: const [0, 0.4, 1],
                                      colors: [
                                        scheme.surfaceContainerLow,
                                        scheme.surfaceContainerLow,
                                        scheme.surfaceContainerLow.withValues(alpha: 0),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                      return Material(
                        color: scheme.surfaceContainerLow,
                        elevation: 3,
                        shadowColor: scheme.shadow,
                        shape: const RoundedRectangleBorder(
                          borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: Listener(
                          onPointerDown: _onPointerDown,
                          onPointerMove: _onPointerMove,
                          onPointerUp: _onPointerEnd,
                          onPointerCancel: _onPointerEnd,
                          child: NotificationListener<ScrollStartNotification>(
                            // A user drag takes over from any pending reveal correction.
                            onNotification: (notification) {
                              if (notification.dragDetails != null) {
                                _revealGeneration++;
                                _holdSheet();
                                _listDragging = true;
                              }
                              return false;
                            },
                            child: CustomScrollView(
                              controller: scrollController,
                              slivers: [
                                // A header taller than half the expanded sheet would leave too little
                                // room for stops if pinned, e.g. with large text, so it scrolls instead.
                                if (_headerPinned)
                                  PinnedHeaderSliver(child: header)
                                else
                                  SliverToBoxAdapter(child: header),
                                SliverPadding(
                                  padding: EdgeInsets.fromLTRB(8, 0, 8, padding.bottom + 16),
                                  sliver: ListenableBuilder(
                                    listenable: _drawer,
                                    builder: (context, child) {
                                      final opacity = _stopListOpacity;
                                      return SliverIgnorePointer(
                                        ignoring: opacity == 0,
                                        sliver: SliverOpacity(opacity: opacity, sliver: child),
                                      );
                                    },
                                    child: _buildStopList(nextBus),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildHandle() => ListenableBuilder(
    listenable: _drawer,
    builder: (context, _) => Semantics(
      button: true,
      label: _isExpanded ? 'Collapse route details' : 'Expand route details',
      onTap: _toggleSheet,
      onIncrease: () => _animateSheet(_stopAbove(_drawer.size)),
      onDecrease: () => _animateSheet(_stopBelow(_drawer.size)),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        onTap: _toggleSheet,
        onVerticalDragStart: _startSheetDrag,
        onVerticalDragUpdate: _dragSheet,
        onVerticalDragEnd: _settleSheet,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 19.5),
          child: Center(
            child: SheetHandle(progress: _sheetProgress),
          ),
        ),
      ),
    ),
  );

  /// The operator's colour, or the service's own colour for NUS shuttles.
  Color _routeColor(AppColors colors) {
    final service = _service;
    if (service == null) return Theme.of(context).colorScheme.primary;
    return service.operator == BusOperator.NUS
        ? colors.getNUSServiceColor(service.serviceNo).$1
        : colors.getOperatorColor(service.operator).$1;
  }

  /// Dragging the sheet by its header takes over from any pending or running list reveal, as a
  /// drag of the list itself does.
  void _startSheetDrag(DragStartDetails details) {
    _revealGeneration++;
    _caught = false;
    _holdSheet();
    _pendingScrollIndex = null;
    // Otherwise a row measured during the drag would retarget the cancelled reveal
    _lastScrollIndex = null;
    _pendingScrollCompensation = 0;
    final controller = _routeScrollController;
    if (controller != null &&
        controller.hasClients &&
        controller.position.isScrollingNotifier.value) {
      controller.jumpTo(controller.offset);
    }
  }

  void _dragSheet(DragUpdateDetails details) {
    if (!_drawer.isAttached) return;
    _drawer.jumpTo(
      (_drawer.size - _drawer.pixelsToSize(details.primaryDelta ?? 0)).clamp(
        _sizeOf(_SheetStop.compact),
        _sizeOf(_SheetStop.expanded),
      ),
    );
  }

  _SheetStop _stopAbove(double size) => _SheetStop.values.firstWhere(
    (stop) => _sizeOf(stop) > size + 0.005,
    orElse: () => _SheetStop.expanded,
  );

  _SheetStop _stopBelow(double size) => _SheetStop.values.lastWhere(
    (stop) => _sizeOf(stop) < size - 0.005,
    orElse: () => _SheetStop.compact,
  );

  /// Stops any release still settling, as the finger now moves the sheet.
  void _holdSheet() {
    _settle.stop();
    _sheetGeneration++;
    _sheetTarget = null;
  }

  void _settleSheet(DragEndDetails details) => _releaseSheet(details.primaryVelocity ?? 0);

  void _onPointerDown(PointerDownEvent event) {
    if (_pointers.isEmpty) {
      _listDragging = false;
      _caught = _settle.isAnimating;
    }
    if (_settle.isAnimating) _holdSheet();
    _pointers[event.pointer] = VelocityTracker.withKind(event.kind)
      ..addPosition(event.timeStamp, event.position);
  }

  void _onPointerMove(PointerMoveEvent event) =>
      _pointers[event.pointer]?.addPosition(event.timeStamp, event.position);

  /// Settles a list drag that moved the sheet as a header drag does, in place of Flutter's snap,
  /// which moves at a constant speed and stops dead.
  void _onPointerEnd(PointerEvent event) {
    final tracker = _pointers.remove(event.pointer);
    if (_pointers.isNotEmpty) return;
    final settle = _listDragging || _caught;
    final velocity = _listDragging && event is PointerUpEvent
        ? tracker?.getVelocity().pixelsPerSecond.dy ?? 0.0
        : 0.0;
    _listDragging = false;
    _caught = false;
    if (!settle) return;
    // The list handles this event after the listener does, so take over once it has
    scheduleMicrotask(() {
      if (!mounted ||
          !_drawer.isAttached ||
          _pointers.isNotEmpty ||
          _settle.isAnimating ||
          _sheetTarget != null) {
        return;
      }
      final size = _drawer.size;
      // At a stop the drag only scrolled the list, which keeps its own momentum
      if (_SheetStop.values.any((stop) => (_sizeOf(stop) - size).abs() < 0.0005)) return;
      _releaseSheet(velocity);
    });
  }

  /// Settles at the stop nearest to where the sheet would coast at [velocity], in pixels per second
  /// downwards, but never past the next stop.
  void _releaseSheet(double velocity) {
    if (!_drawer.isAttached) return;
    final size = _drawer.size;
    final speed = -_drawer.pixelsToSize(velocity);
    final coasted = size + speed * 0.4;
    final stop = _SheetStop.values
        .sublist(_stopBelow(size).index, _stopAbove(size).index + 1)
        .reduce((a, b) => (_sizeOf(a) - coasted).abs() < (_sizeOf(b) - coasted).abs() ? a : b);
    final target = _sizeOf(stop);
    // Any faster than this and the spring would overshoot
    final limit = _settleFrequency * (target - size).abs();
    _sheetTarget = stop;
    final generation = ++_sheetGeneration;
    // Stops Flutter's ballistic snap before the next frame can tick it.
    _settle.value = size;
    unawaited(
      _settle
          .animateWith(
            SpringSimulation(
              _settleSpring,
              size,
              target,
              speed.clamp(-limit, limit),
              tolerance: const Tolerance(distance: 0.0005, velocity: 0.005),
              snapToEnd: true,
            ),
          )
          .then((_) => _onSheetArrived(stop, generation)),
    );
  }

  /// Opens the sheet one stop at a time, and returns it to half once expanded.
  void _toggleSheet() {
    final belowHalf = _drawer.isAttached && _drawer.size < _sizeOf(_SheetStop.half) - 0.02;
    _animateSheet(belowHalf || _isExpanded ? _SheetStop.half : _SheetStop.expanded);
  }

  Widget _buildStopList(({LatLng location, IndivArrivalInfo arrival})? nextBus) {
    if (_loading) {
      return SliverList.separated(
        itemCount: 8,
        separatorBuilder: (_, _) => const SizedBox(height: 8),
        itemBuilder: (_, _) => SkeletonLine(
          style: SkeletonLineStyle(height: 60, borderRadius: BorderRadius.circular(16)),
        ),
      );
    }
    if (_loadFailed || _routes.isEmpty) {
      return SliverToBoxAdapter(
        child: ErrorText(
          enableBackground: true,
          title: _service == null ? "Couldn't load service information" : "Couldn't load routes",
          action: TextButton(onPressed: _loadService, child: const Text('Retry')),
        ),
      );
    }
    final lastPassed = nextBus == null ? null : _lastStopPassedBy(nextBus);
    return BusRoutesList(
      routes: _routes,
      currentStopCode: widget.currentStopCode,
      busRowIndex: lastPassed == null ? null : lastPassed + 1,
      selectedStopIndex: _selectedStopIndex,
      onRowExtentChanged: _onRowExtentChanged,
      onActionsExtentChanged: _onActionsExtentChanged,
      onStopTap: (index) => _tapStopCard(_routes[index].busStop, index: index),
    );
  }
}
