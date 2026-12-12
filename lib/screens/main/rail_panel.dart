part of 'mrt_map_screen.dart';

bool _bodyOf(_Panel? p) => p != null && (p.station != null || p.line != null || p.fast != null);

extension _RailSheet on MrtMapState {
  Journey? _journeyOf(_Panel p) => p.preferFew ? p.few : p.fast;

  /// Changes whenever the body shows something else, including another journey or route option.
  String _bodyKeyOf(_Panel p) => p.station == null && p.line == null
      ? 'plan:${p.from?.name}:${p.to?.name}:${p.preferFew}'
      : _keyOf(p);

  /// Changes whenever the header shows something else, e.g. another station.
  String _keyOf(_Panel p) => p.station != null
      ? 'station:${p.fast != null}'
      : p.line != null
      ? 'line:${p.line}'
      : 'plan';

  Widget _sheet(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final p = _shown!;
    final height = viewport.height;
    final pinnedHeader = _header <= _expanded * height / 2;
    final key = _keyOf(p);
    // Under reduced motion, swaps still fade; only movement and resizing go.
    final duration = reduced ? RailMotion.fade : RailMotion.swap;

    final header = GestureDetector(
      onVerticalDragStart: pinnedHeader ? _startDrag : null,
      onVerticalDragUpdate: pinnedHeader ? _drag : null,
      onVerticalDragEnd: pinnedHeader ? _settle : null,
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
                // The handle comes and goes with the body, resizing with the header below it.
                _resize(
                  child: AnimatedSwitcher(
                    duration: duration,
                    layoutBuilder: _incoming,
                    child: _bodyOf(p)
                        ? KeyedSubtree(key: const ValueKey('handle'), child: _handle())
                        : const SizedBox(key: ValueKey('spacer'), height: 20),
                  ),
                ),
                _resize(
                  // A different panel fades through: the old header leaves before the new one
                  // arrives, so the two never overlap.
                  child: AnimatedSwitcher(
                    duration: duration,
                    switchInCurve: RailMotion.fadeIn,
                    switchOutCurve: RailMotion.fadeOut,
                    layoutBuilder: _incoming,
                    transitionBuilder: (child, animation) => FadeTransition(
                      opacity: animation,
                      child: reduced
                          ? child
                          : SlideTransition(
                              position: Tween(
                                begin: const Offset(0, .04),
                                end: Offset.zero,
                              ).animate(animation),
                              child: child,
                            ),
                    ),
                    child: KeyedSubtree(
                      key: ValueKey(key),
                      child: MeasureSize(
                        // Handle and fade below are fixed: 48 + 10, or 20 + 12 without a body.
                        // The outgoing header is rebuilt as it fades and reports its old height again;
                        // only the current panel's header sizes the sheet.
                        onChange: (size) {
                          if (_shown != null && _keyOf(_shown!) == key) {
                            _onHeader(size.height + (_bodyOf(p) ? 58 : 32));
                          }
                        },
                        child: _headerOf(context, p),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          // As on the bus route sheet, rows scrolling under the header fade out rather than
          // meeting a hard edge. It sits outside the header's fill, which would hide them.
          if (_bodyOf(p))
            SizedBox(
              // Half the fade takes space; the rest overlaps the first row's top padding, so the
              // list starts close under the header.
              height: 10,
              child: OverflowBox(
                alignment: Alignment.topCenter,
                maxHeight: 20,
                child: IgnorePointer(
                  child: Container(
                    height: 20,
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        stops: const [0, .4, 1],
                        colors: [
                          scheme.surfaceContainerLow,
                          scheme.surfaceContainerLow,
                          scheme.surfaceContainerLow.withValues(alpha: 0),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            )
          else
            ColoredBox(
              color: scheme.surfaceContainerLow,
              child: const SizedBox(height: 12),
            ),
        ],
      ),
    );

    return AnimatedBuilder(
      animation: Listenable.merge([_slide, _extent]),
      builder: (context, child) => Transform.translate(
        // Slides from wherever the sheet is, so an expanded sheet leaves the screen too.
        offset: Offset(
          0,
          (1 - _slide.value) * ((_extent.value > 0 ? _extent.value : _compact) * height + 24),
        ),
        child: child,
      ),
      child: Align(
        alignment: Alignment.bottomCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: DraggableScrollableSheet(
            controller: sheet,
            snap: true,
            initialChildSize: _compact,
            minChildSize: math.min(_floor ?? _compact, _compact),
            maxChildSize: _top,
            builder: (context, controller) {
              _scroll = controller;
              return Material(
                color: scheme.surfaceContainerLow,
                elevation: 3,
                shadowColor: scheme.shadow,
                shape: const RoundedRectangleBorder(
                  borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
                ),
                clipBehavior: Clip.antiAlias,
                child: _scrollView(p, controller, header, pinnedHeader, duration),
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _scrollView(
    _Panel p,
    ScrollController controller,
    Widget header,
    bool pinnedHeader,
    Duration duration,
  ) => CustomScrollView(
    controller: controller,
    slivers: [
      if (pinnedHeader) PinnedHeaderSliver(child: header) else SliverToBoxAdapter(child: header),
      SliverToBoxAdapter(
        child: AnimatedSwitcher(
          duration: duration,
          switchInCurve: RailMotion.fadeIn,
          switchOutCurve: RailMotion.fadeOut,
          layoutBuilder: (current, previous) => Stack(
            alignment: Alignment.topCenter,
            children: [
              for (final child in previous) Positioned(top: 0, left: 0, right: 0, child: child),
              ?current,
            ],
          ),
          child: KeyedSubtree(
            key: ValueKey(_bodyKeyOf(p)),
            child: _bodyContent(p),
          ),
        ),
      ),
      SliverPadding(padding: EdgeInsets.only(bottom: _padding.bottom + _bar + 24)),
    ],
  );

  /// Fades an optional control in and out below the one before it; the header's resize animates
  /// the space it takes.
  Widget _appear(Widget? child) => AnimatedSwitcher(
    duration: reduced ? RailMotion.fade : RailMotion.swap,
    switchInCurve: RailMotion.fadeIn,
    switchOutCurve: RailMotion.fadeOut,
    layoutBuilder: _incomingStart,
    child: child == null
        ? const SizedBox(key: ValueKey('none'), width: double.infinity)
        : Padding(key: child.key, padding: const EdgeInsets.only(top: 12), child: child),
  );

  /// Only the incoming child sizes a switcher; the outgoing one fades over it.
  static Widget _incoming(Widget? current, List<Widget> previous) => Stack(
    alignment: Alignment.topCenter,
    children: [
      for (final child in previous) Positioned(top: 0, left: 0, right: 0, child: child),
      ?current,
    ],
  );

  /// [_incoming] for content that reads from the leading edge, such as a heading.
  static Widget _incomingStart(Widget? current, List<Widget> previous) => Stack(
    alignment: AlignmentDirectional.topStart,
    children: [
      for (final child in previous) Positioned(top: 0, left: 0, right: 0, child: child),
      ?current,
    ],
  );

  /// Animates height changes, except under reduced motion where they apply at once.
  Widget _resize({required Widget child}) => reduced
      ? child
      : AnimatedSize(
          duration: RailMotion.swap,
          curve: Curves.easeOutCubic,
          alignment: Alignment.topCenter,
          child: child,
        );

  Widget _handle() => ListenableBuilder(
    listenable: sheet,
    builder: (context, _) {
      final progress = sheet.isAttached
          ? ((sheet.size - _compact) / math.max(.01, _expanded - _compact))
          : 0.0;
      return Semantics(
        button: true,
        label: expanded ? 'Collapse details' : 'Expand details',
        onTap: toggleSheet,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          excludeFromSemantics: true,
          onTap: toggleSheet,
          onVerticalDragStart: _startDrag,
          onVerticalDragUpdate: _drag,
          onVerticalDragEnd: _settle,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 19.5),
            child: Center(child: SheetHandle(progress: progress)),
          ),
        ),
      );
    },
  );

  Widget _headerOf(BuildContext context, _Panel p) {
    if (p.station != null) return _stationHeader(context, p);
    if (p.line != null) return _lineHeader(context, p.line!);
    return _planHeader(context, p);
  }

  Widget _bodyContent(_Panel p) {
    if (p.station != null) {
      return Padding(
        // Clear of the header's fade, which overlaps the body's first 10pt.
        padding: const EdgeInsets.only(top: 14),
        child: RailSchedule(station: p.station!, rail: rail),
      );
    }
    if (p.line != null) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: RailLineStops(
          line: p.line!,
          stations: lineStations(p.line!),
          rail: rail,
          onStation: _inspect,
        ),
      );
    }
    final trip = _journeyOf(p);
    if (trip == null) return const SizedBox(width: double.infinity);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: RailJourneyTimeline(journey: trip, rail: rail, onStation: _inspect),
    );
  }

  /// Shows a station picked from a list, collapsing the sheet so the map can show it.
  void _inspect(Station station) {
    showStation(station);
    if (expanded) _snap(_compact);
  }

  /// A plain icon button, matching the back button the station header shows while planning.
  Widget _closeButton({required String tooltip, required VoidCallback onPressed}) => IconButton(
    tooltip: tooltip,
    onPressed: onPressed,
    icon: const AppSymbol(Symbols.close_rounded),
  );

  Widget _stationHeader(BuildContext context, _Panel p) {
    final scheme = Theme.of(context).colorScheme;
    final station = p.station!;
    final inJourney = p.fast != null;
    // The step that completes a journey is the prominent action; before planning, starting one.
    final planning = p.from != null || p.to != null;
    final primaryFrom = !planning || (p.to != null && p.from == null);
    final primaryTo = p.from != null && p.to == null;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 14,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 8,
            children: [
              // While planning, a station is a detail of the plan: one way back to it.
              if (planning)
                IconButton(
                  tooltip: inJourney ? 'Back to journey' : 'Back to planning',
                  onPressed: closeStation,
                  icon: const AppSymbol(Symbols.arrow_back_rounded),
                ),
              Expanded(
                // Another station keeps the header in place; only its name and codes fade through.
                child: AnimatedSwitcher(
                  duration: reduced ? RailMotion.fade : const Duration(milliseconds: 200),
                  switchInCurve: RailMotion.fadeIn,
                  switchOutCurve: RailMotion.fadeOut,
                  layoutBuilder: _incomingStart,
                  child: Column(
                    key: ValueKey(station.name),
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 8,
                    children: [
                      Text(
                        station.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: AppTypography.screenHeading.copyWith(fontSize: 28, height: 1.15),
                      ),
                      StationCodes(station: station, rail: rail),
                    ],
                  ),
                ),
              ),
              if (!planning) _closeButton(tooltip: 'Close', onPressed: clear),
            ],
          ),
          if (station.walk != null)
            Row(
              spacing: 8,
              children: [
                AppSymbol(
                  Symbols.directions_walk_rounded,
                  size: 20,
                  color: scheme.onSurfaceVariant,
                ),
                Expanded(
                  child: Text(
                    'Tap out to change lines · about ${(station.walk! / 60).round()} min walk',
                    style: AppTypography.caption.copyWith(color: scheme.onSurfaceVariant),
                  ),
                ),
              ],
            ),
          Row(
            spacing: 8,
            children: [
              _ActionTile(
                icon: Symbols.trip_origin_rounded,
                label: 'From here',
                tooltip: 'Start a journey here',
                primary: primaryFrom && station != p.to,
                // Starting at the destination leaves the destination to choose again.
                onPressed: station == p.from
                    ? null
                    : () => endpoints(station, station == p.to ? null : p.to),
              ),
              _ActionTile(
                icon: Symbols.distance_rounded,
                label: 'To here',
                tooltip: 'Set as destination',
                primary: primaryTo && station != p.from,
                onPressed: station == p.to
                    ? null
                    : () => endpoints(station == p.from ? null : p.from, station),
              ),
              _ActionTile(
                icon: Symbols.map_rounded,
                label: 'Street map',
                tooltip: 'Show on street map',
                onPressed: () => widget.onStreet(station),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _lineHeader(BuildContext context, String track) {
    final scheme = Theme.of(context).colorScheme;
    final count = lineStations(track).length;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
      child: Row(
        spacing: 12,
        children: [
          Container(
            width: 6,
            height: 44,
            decoration: BoxDecoration(
              color: rail.colors[track],
              borderRadius: BorderRadius.circular(3),
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 2,
              children: [
                Text(
                  rail.names[track]!,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.screenHeading.copyWith(fontSize: 28, height: 1.15),
                ),
                Text(
                  track == 'CG' ? 'Changi Airport branch · $count stations' : '$count stations',
                  style: AppTypography.body.copyWith(color: scheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
          _closeButton(tooltip: 'Close', onPressed: clear),
        ],
      ),
    );
  }

  Widget _planHeader(BuildContext context, _Panel p) {
    final scheme = Theme.of(context).colorScheme;
    final colors = context.watch<AppColors>();
    final trip = _journeyOf(p);
    // Under reduced motion, swaps still fade; only movement and resizing go.
    final duration = reduced ? RailMotion.fade : RailMotion.swap;
    final alternatives =
        p.fast != null && p.few != null && p.fast!.legs.length != p.few!.legs.length;
    String minutes(Journey j) => '${(j.seconds / 60).round()} min';
    String transfers(Journey j) => switch (j.legs.length) {
      1 => 'Direct',
      2 => '1 transfer',
      final n => '${n - 1} transfers',
    };

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AnimatedSwitcher(
            duration: duration,
            switchInCurve: RailMotion.fadeIn,
            switchOutCurve: RailMotion.fadeOut,
            child: trip == null
                ? Row(
                    key: const ValueKey('pending'),
                    children: [
                      Expanded(
                        child: Text(
                          'Plan a journey',
                          style: AppTypography.screenHeading.copyWith(fontSize: 28, height: 1.15),
                        ),
                      ),
                      TextButton(onPressed: clear, child: const Text('Cancel')),
                    ],
                  )
                : Row(
                    key: const ValueKey('journey'),
                    spacing: 8,
                    children: [
                      Expanded(
                        child: Semantics(
                          label:
                              '${minutes(trip)}, ${trip.count} ${trip.count == 1 ? 'stop' : 'stops'}, '
                              '${transfers(trip).toLowerCase()}',
                          excludeSemantics: true,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text.rich(
                                TextSpan(
                                  children: [
                                    TextSpan(text: '${(trip.seconds / 60).round()}'),
                                    TextSpan(
                                      text: ' min',
                                      style: AppTypography.sectionSubtitle.copyWith(
                                        color: scheme.onSurfaceVariant,
                                      ),
                                    ),
                                  ],
                                ),
                                style: AppTypography.screenHeading.copyWith(height: 1.1),
                              ),
                              Text(
                                '${trip.count} ${trip.count == 1 ? 'stop' : 'stops'} · '
                                '${transfers(trip)}',
                                style: AppTypography.body.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      _closeButton(tooltip: 'Clear journey', onPressed: clear),
                    ],
                  ),
          ),
          const SizedBox(height: 12),
          Material(
            color: scheme.surfaceContainer,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            clipBehavior: Clip.antiAlias,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(4, 4, 8, 4),
              child: Row(
                spacing: 8,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _EndpointRow(
                          station: p.from,
                          rail: rail,
                          label: 'From',
                          placeholder: 'Starting station',
                          icon: Symbols.trip_origin_rounded,
                          color: colors.prettyGreen,
                          enter: const Offset(0, .6),
                          waiting: p.from == null,
                          onTap: p.from == null ? null : () => showStation(p.from!),
                          suggestion: p.from == null && nearest != null && nearest != p.to
                              ? nearest
                              : null,
                          onSuggestion: () => endpoints(nearest, p.to),
                        ),
                        SizedBox(
                          height: 9,
                          child: Row(
                            children: [
                              SizedBox(
                                width: 44,
                                child: OverflowBox(
                                  maxHeight: 20,
                                  child: AppSymbol(
                                    Symbols.south_rounded,
                                    size: 18,
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                              Expanded(
                                child: Divider(
                                  height: 9,
                                  thickness: 1,
                                  indent: 4,
                                  endIndent: 8,
                                  color: scheme.outlineVariant.withValues(alpha: .5),
                                ),
                              ),
                            ],
                          ),
                        ),
                        _EndpointRow(
                          station: p.to,
                          rail: rail,
                          label: 'To',
                          placeholder: 'Destination',
                          icon: Symbols.distance_rounded,
                          color: colors.sortaRed,
                          enter: const Offset(0, -.6),
                          waiting: p.from != null && p.to == null,
                          onTap: p.to == null ? null : () => showStation(p.to!),
                        ),
                      ],
                    ),
                  ),
                  IconButton.filled(
                    tooltip: 'Swap stations',
                    onPressed: swap,
                    icon: AnimatedRotation(
                      turns: _swapTurns,
                      duration: reduced ? Duration.zero : const Duration(milliseconds: 250),
                      curve: Curves.easeInOutCubicEmphasized,
                      child: const AppSymbol(Symbols.swap_vert_rounded, size: 28),
                    ),
                  ),
                ],
              ),
            ),
          ),
          _appear(
            alternatives
                ? _RouteToggle(
                    key: const ValueKey('alternatives'),
                    // Each option names what it gives: speed, or its transfer count.
                    options: [
                      ('Fastest', minutes(p.fast!)),
                      (transfers(p.few!), minutes(p.few!)),
                    ],
                    selected: p.preferFew ? 1 : 0,
                    onSelected: (i) {
                      if ((i == 1) == p.preferFew) return;
                      update(() => preferFew = i == 1);
                      reveal.value = 1;
                      fit(journey!.stations);
                    },
                  )
                : null,
          ),
        ],
      ),
    );
  }
}

/// One end of a journey in the endpoint card, or a prompt to pick it on the map.
class _EndpointRow extends StatelessWidget {
  const _EndpointRow({
    required this.station,
    required this.rail,
    required this.label,
    required this.placeholder,
    required this.icon,
    required this.color,
    required this.waiting,
    this.onTap,
    this.suggestion,
    this.onSuggestion,
    this.enter = Offset.zero,
  });

  final Station? station;
  final RailNetwork rail;
  final String label, placeholder;
  final IconData icon;
  final Color color;

  /// Whether this is the end the map is waiting for a tap to fill.
  final bool waiting;
  final VoidCallback? onTap;

  /// A station offered for this empty end, such as the nearest one.
  final Station? suggestion;
  final VoidCallback? onSuggestion;

  /// Where a new station slides in from, as a fraction of the row: the other row's side, so a
  /// swap reads as the two trading places.
  final Offset enter;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final reduced = MediaQuery.disableAnimationsOf(context);
    final s = station;
    return Semantics(
      label: label,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: onTap,
          customBorder: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Row(
              spacing: 12,
              children: [
                AppSymbol(icon, fill: true, size: 28, color: color),
                Expanded(
                  child: ClipRect(
                    child: AnimatedSwitcher(
                      duration: reduced ? RailMotion.fade : const Duration(milliseconds: 250),
                      switchInCurve: Curves.easeInOutCubicEmphasized,
                      switchOutCurve: Curves.easeInOutCubicEmphasized,
                      layoutBuilder: _RailSheet._incomingStart,
                      transitionBuilder: (child, animation) => FadeTransition(
                        opacity: animation,
                        child: reduced
                            ? child
                            : SlideTransition(
                                position: Tween(
                                  begin: enter,
                                  end: Offset.zero,
                                ).animate(animation),
                                child: child,
                              ),
                      ),
                      child: s == null
                          ? Column(
                              key: const ValueKey(null),
                              crossAxisAlignment: CrossAxisAlignment.start,
                              spacing: 2,
                              children: [
                                Text(
                                  placeholder,
                                  style: AppTypography.bodyLarge.copyWith(
                                    fontWeight: FontWeight.w500,
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                                if (waiting)
                                  Text(
                                    'Tap a station on the map',
                                    style: AppTypography.caption.copyWith(color: scheme.primary),
                                  ),
                                if (suggestion case final nearest?)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 6),
                                    child: ActionChip(
                                      avatar: const AppSymbol(Symbols.near_me_rounded, fill: true),
                                      label: Text('Start from ${nearest.name}'),
                                      tooltip: 'Start from the nearest station',
                                      onPressed: onSuggestion,
                                    ),
                                  ),
                              ],
                            )
                          : Column(
                              key: ValueKey(s.name),
                              crossAxisAlignment: CrossAxisAlignment.start,
                              spacing: 4,
                              children: [
                                Text(
                                  s.name,
                                  maxLines: 1,
                                  softWrap: false,
                                  overflow: TextOverflow.fade,
                                  style: AppTypography.sectionSubtitle,
                                ),
                                StationCodes(station: s, rail: rail, dense: true),
                              ],
                            ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// An action in the bus route style: an icon over a short label, sharing the row equally.
class _ActionTile extends StatelessWidget {
  const _ActionTile({
    required this.icon,
    required this.label,
    required this.tooltip,
    required this.onPressed,
    this.primary = false,
  });

  final IconData icon;
  final String label, tooltip;
  final VoidCallback? onPressed;
  final bool primary;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = onPressed != null;
    final background = !enabled
        ? scheme.surfaceContainer
        : primary
        ? scheme.primary
        : scheme.secondaryContainer;
    final foreground = !enabled
        ? scheme.onSurface.withValues(alpha: .38)
        : primary
        ? scheme.onPrimary
        : scheme.onSecondaryContainer;
    return Expanded(
      child: Tooltip(
        message: tooltip,
        child: Semantics(
          button: true,
          enabled: enabled,
          child: AnimatedContainer(
            // A colour change, so it fades under reduced motion too.
            duration: RailMotion.fade,
            curve: Curves.easeOutCubic,
            decoration: BoxDecoration(
              color: background,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                onTap: onPressed,
                borderRadius: BorderRadius.circular(12),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
                  child: Column(
                    spacing: 2,
                    children: [
                      AppSymbol(icon, fill: true, size: 22, color: foreground),
                      Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTypography.caption.copyWith(
                          color: foreground,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A choice between a journey's routes: a tonal pill slides between options on a track shaped
/// like the endpoint card above it.
class _RouteToggle extends StatelessWidget {
  const _RouteToggle({
    super.key,
    required this.options,
    required this.selected,
    required this.onSelected,
  });

  /// Each option's name and its detail, such as its duration.
  final List<(String, String)> options;
  final int selected;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final reduced = MediaQuery.disableAnimationsOf(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: scheme.surfaceContainer,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: Stack(
          children: [
            Positioned.fill(
              child: AnimatedAlign(
                alignment: Alignment(-1 + 2 * selected / (options.length - 1), 0),
                duration: reduced ? Duration.zero : RailMotion.swap,
                curve: Curves.easeInOutCubic,
                child: FractionallySizedBox(
                  widthFactor: 1 / options.length,
                  heightFactor: 1,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: scheme.secondaryContainer,
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
              ),
            ),
            Material(
              type: MaterialType.transparency,
              child: Row(
                children: [
                  for (final (i, (name, detail)) in options.indexed)
                    Expanded(
                      child: Semantics(
                        button: true,
                        selected: i == selected,
                        inMutuallyExclusiveGroup: true,
                        child: InkWell(
                          onTap: () => onSelected(i),
                          borderRadius: BorderRadius.circular(12),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: AppTypography.body.copyWith(
                                    fontWeight: FontWeight.w600,
                                    color: i == selected
                                        ? scheme.onSecondaryContainer
                                        : scheme.onSurfaceVariant,
                                  ),
                                ),
                                Text(
                                  detail,
                                  style: AppTypography.caption.copyWith(
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
