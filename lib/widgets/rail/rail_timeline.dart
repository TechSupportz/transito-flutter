import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:provider/provider.dart';
import 'package:transito/models/app/app_colors.dart';
import 'package:transito/models/app/app_typography.dart';
import 'package:transito/rail/network.dart';
import 'package:transito/widgets/common/app_symbol.dart';
import 'package:transito/widgets/rail/rail_badge.dart';

const double _railWidth = 48;

/// A line's name, calling the airport branch by its own name rather than the East-West Line's.
String lineName(RailNetwork rail, String line) =>
    line == 'CG' ? 'Changi Airport branch' : rail.names[line]!;

enum _Node { none, stop, interchange, origin, destination }

/// A journey as a timeline in the bus route style: where to board, which way to ride, where to
/// transfer and where to get off, with each ride's intermediate stops folded away.
class RailJourneyTimeline extends StatelessWidget {
  const RailJourneyTimeline({
    super.key,
    required this.journey,
    required this.rail,
    required this.onStation,
    this.timing,
  });

  final Journey journey;
  final RailNetwork rail;
  final ValueChanged<Station> onStation;
  final JourneyLastTrain? timing;

  Widget? _legWarningNote(BuildContext context, int i) {
    final t = timing;
    if (t == null || !t.hasWarning) return null;
    final scheme = Theme.of(context).colorScheme;
    final colors = context.watch<AppColors>();
    final dark = Theme.of(context).brightness == Brightness.dark;
    final warningTint = dark
        ? colors.notReallyYellow
        : Color.lerp(colors.notReallyYellow, scheme.onSurface, .42)!;
    String fmt(DateTime dt) => TimeOfDay.fromDateTime(dt).format(context);
    final legLast = t.legLasts[i];
    final rem = t.remainingFor(i);

    return switch (t.status) {
      LastTrainStatus.running => null,
      LastTrainStatus.beforeFirst =>
        i == 0
            ? _Note(icon: Symbols.schedule_rounded, text: 'First train at ${fmt(t.legFirsts[0])}')
            : null,
      LastTrainStatus.ended =>
        i == 0 || t.at.isAfter(legLast)
            ? _Note(
                icon: Symbols.warning_rounded,
                text: 'Last train left at ${fmt(legLast)}',
                color: scheme.error,
                bold: true,
              )
            : rem.isNegative
            ? _Note(
                icon: Symbols.warning_rounded,
                text: 'Last train at ${fmt(legLast)}',
                color: scheme.error,
                bold: true,
              )
            : null,
      LastTrainStatus.missedTransfer =>
        i > 0 && rem.isNegative
            ? _Note(
                icon: Symbols.warning_rounded,
                text: t.at.isAfter(legLast)
                    ? 'Last train left at ${fmt(legLast)}'
                    : "Last train at ${fmt(legLast)} · won't make this transfer",
                color: scheme.error,
                bold: true,
              )
            : i == 0 && rem <= RailNetwork.lastTrainWarningWindow
            ? _Note(
                icon: Symbols.schedule_rounded,
                text: 'Last train at ${fmt(legLast)}',
                color: warningTint,
                bold: true,
              )
            : null,
      LastTrainStatus.soon =>
        rem <= RailNetwork.lastTrainWarningWindow
            ? _Note(
                icon: Symbols.schedule_rounded,
                text: 'Last train at ${fmt(legLast)}',
                color: warningTint,
                bold: true,
              )
            : null,
    };
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final legs = journey.legs;
    final destination = legs.last.stops.last;
    final last = rail.colors[legs.last.line]!;
    // Station nodes sit on the name's line, not the middle of the notes below it.
    final anchor = 10 + MediaQuery.textScalerOf(context).scale(18) * 1.3 / 2;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, leg) in legs.indexed) ...[
          _TimelineRow(
            above: i == 0 ? null : rail.colors[legs[i - 1].line],
            below: rail.colors[leg.line]!,
            node: i == 0 ? _Node.origin : _Node.interchange,
            anchor: anchor,
            onTap: () => onStation(leg.stops.first),
            child: _StationText(
              station: leg.stops.first,
              rail: rail,
              line: leg.line,
              bold: true,
              lines: [
                if (i > 0)
                  _Note(
                    icon: Symbols.transfer_within_a_station_rounded,
                    text: legs[i - 1].line == leg.line
                        ? 'Change trains'
                        : 'Transfer to the ${lineName(rail, leg.line)}',
                    color: scheme.primary,
                    bold: true,
                  ),
                // Only changing between lines at a split station means tapping out.
                if (i > 0 && legs[i - 1].line != leg.line && leg.stops.first.walk != null)
                  _Note(
                    icon: Symbols.directions_walk_rounded,
                    text:
                        'Tap out to transfer · about ${(leg.stops.first.walk! / 60).round()} min walk',
                  ),
                if (i == 0)
                  _Note(text: rideOn(lineName(rail, leg.line), leg.head))
                else
                  _Note(text: boarding(leg.head)),
                ?_legWarningNote(context, i),
              ],
            ),
          ),
          _RideRow(
            key: ValueKey('${leg.line}:${leg.stops.first.name}:${leg.stops.last.name}'),
            leg: leg,
            rail: rail,
            onStation: onStation,
          ),
        ],
        _TimelineRow(
          above: last,
          node: _Node.destination,
          anchor: anchor,
          onTap: () => onStation(destination),
          child: _StationText(
            station: destination,
            rail: rail,
            line: legs.last.line,
            bold: true,
            lines: const [_Note(text: 'Alight here')],
          ),
        ),
      ],
    );
  }
}

/// One train ride between boarding and alighting, expandable to its intermediate stops.
class _RideRow extends StatefulWidget {
  const _RideRow({super.key, required this.leg, required this.rail, required this.onStation});

  final Leg leg;
  final RailNetwork rail;
  final ValueChanged<Station> onStation;

  @override
  State<_RideRow> createState() => _RideRowState();
}

class _RideRowState extends State<_RideRow> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final leg = widget.leg;
    final color = widget.rail.colors[leg.line]!;
    final stops = leg.stops.length - 1;
    final between = leg.stops.sublist(1, leg.stops.length - 1);
    final minutes = (leg.seconds / 60).round().clamp(1, 999);
    final summary = '$stops ${stops == 1 ? 'stop' : 'stops'} · $minutes min';
    final reduced = MediaQuery.disableAnimationsOf(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _TimelineRow(
          above: color,
          below: color,
          onTap: between.isEmpty ? null : () => setState(() => _open = !_open),
          child: Semantics(
            expanded: between.isEmpty ? null : _open,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(
                spacing: 4,
                children: [
                  Flexible(
                    child: Text(
                      summary,
                      style: AppTypography.caption.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ),
                  if (between.isNotEmpty)
                    AnimatedRotation(
                      turns: _open ? .5 : 0,
                      duration: reduced ? Duration.zero : const Duration(milliseconds: 200),
                      curve: Curves.easeOutCubic,
                      child: AppSymbol(
                        Symbols.expand_more_rounded,
                        size: 20,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
        AnimatedSize(
          // Zero would restart during layout; reduced motion still resolves within a frame.
          duration: Duration(milliseconds: reduced ? 1 : 250),
          curve: Curves.easeOutCubic,
          alignment: Alignment.topCenter,
          child: _open
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final s in between)
                      _TimelineRow(
                        above: color,
                        below: color,
                        node: s.codes.length > 1 ? _Node.interchange : _Node.stop,
                        dense: true,
                        onTap: () => widget.onStation(s),
                        child: _StationText(station: s, rail: widget.rail, line: leg.line),
                      ),
                  ],
                )
              : const SizedBox(width: double.infinity),
        ),
      ],
    );
  }
}

/// Every station of a line in order, on a rail in the line's colour.
class RailLineStops extends StatelessWidget {
  const RailLineStops({
    super.key,
    required this.line,
    required this.stations,
    required this.rail,
    required this.onStation,
  });

  final String line;
  final List<Station> stations;
  final RailNetwork rail;
  final ValueChanged<Station> onStation;

  @override
  Widget build(BuildContext context) {
    final color = rail.colors[line]!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, s) in stations.indexed)
          _TimelineRow(
            above: i == 0 ? null : color,
            below: i == stations.length - 1 ? null : color,
            node: s.codes.length > 1 ? _Node.interchange : _Node.stop,
            onTap: () => onStation(s),
            child: _StationText(station: s, rail: rail, line: line, bold: s.codes.length > 1),
          ),
      ],
    );
  }
}

/// A station's name with its code on [line], then any other codes and notes.
class _StationText extends StatelessWidget {
  const _StationText({
    required this.station,
    required this.rail,
    required this.line,
    this.bold = false,
    this.lines = const [],
  });

  final Station station;
  final RailNetwork rail;
  final String line;
  final bool bold;
  final List<Widget> lines;

  @override
  Widget build(BuildContext context) {
    final others = station.codes.where((c) => RailNetwork.lineOf(c) != line);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 4,
        children: [
          // Wraps rather than overflowing when large text meets a three-line interchange.
          Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              RailCodeBadge(codeOn(station, line), color: rail.colors[line]!, dense: !bold),
              Text(
                station.name,
                style: (bold ? AppTypography.bodyLarge : AppTypography.body).copyWith(
                  fontWeight: bold ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
              for (final code in others)
                RailCodeBadge(code, color: rail.colors[RailNetwork.lineOf(code)]!, dense: true),
            ],
          ),
          ...lines,
        ],
      ),
    );
  }
}

class _Note extends StatelessWidget {
  const _Note({required this.text, this.icon, this.color, this.bold = false});

  final String text;
  final IconData? icon;
  final Color? color;
  final bool bold;

  @override
  Widget build(BuildContext context) {
    final tint = color ?? Theme.of(context).colorScheme.onSurfaceVariant;
    return Row(
      spacing: 6,
      children: [
        if (icon != null) AppSymbol(icon!, size: 18, color: tint),
        Flexible(
          child: Text(
            text,
            style: AppTypography.caption.copyWith(
              color: tint,
              fontWeight: bold ? FontWeight.w600 : FontWeight.w400,
            ),
          ),
        ),
      ],
    );
  }
}

/// A row with the rail drawn down its left edge and an optional node on it.
class _TimelineRow extends StatelessWidget {
  const _TimelineRow({
    required this.child,
    this.above,
    this.below,
    this.node = _Node.none,
    this.dense = false,
    this.anchor,
    this.onTap,
  });

  final Widget child;
  final Color? above, below;
  final _Node node;
  final bool dense;

  /// How far down the node sits; the middle of the row when null.
  final double? anchor;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final colors = context.watch<AppColors>();
    final Widget? marker = switch (node) {
      _Node.origin => AppSymbol(
        Symbols.trip_origin_rounded,
        fill: true,
        size: 22,
        color: colors.prettyGreen,
      ),
      _Node.destination => AppSymbol(
        Symbols.distance_rounded,
        fill: true,
        size: 22,
        color: colors.sortaRed,
      ),
      _ => null,
    };
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: Stack(
        children: [
          Positioned(
            left: 0,
            top: 0,
            bottom: 0,
            width: _railWidth,
            child: CustomPaint(
              painter: _RailPainter(
                above: above,
                below: below,
                node: node,
                ink: scheme.onSurface,
                surface: scheme.surfaceContainerLow,
                dense: dense,
                anchor: anchor,
              ),
              child: marker == null
                  ? null
                  : Align(
                      alignment: anchor == null ? Alignment.center : Alignment.topCenter,
                      child: Padding(
                        // The marker is 26 high.
                        padding: EdgeInsets.only(top: anchor == null ? 0 : anchor! - 13),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: scheme.surfaceContainerLow,
                            shape: BoxShape.circle,
                          ),
                          child: Padding(padding: const EdgeInsets.all(2), child: marker),
                        ),
                      ),
                    ),
            ),
          ),
          Padding(padding: const EdgeInsets.fromLTRB(_railWidth, 0, 16, 0), child: child),
        ],
      ),
    );
  }
}

class _RailPainter extends CustomPainter {
  const _RailPainter({
    required this.above,
    required this.below,
    required this.node,
    required this.ink,
    required this.surface,
    required this.dense,
    this.anchor,
  });

  final Color? above, below;
  final _Node node;
  final Color ink, surface;
  final bool dense;
  final double? anchor;

  @override
  void paint(Canvas canvas, Size size) {
    final x = size.width / 2;
    final mid = anchor ?? size.height / 2;
    final rail = Paint()..strokeWidth = 4;
    if (above != null) canvas.drawLine(Offset(x, 0), Offset(x, mid), rail..color = above!);
    if (below != null) {
      canvas.drawLine(Offset(x, mid), Offset(x, size.height), rail..color = below!);
    }
    if (node == _Node.stop || node == _Node.interchange) {
      final interchange = node == _Node.interchange;
      final radius = interchange ? (dense ? 6.0 : 8.0) : (dense ? 4.5 : 5.5);
      canvas.drawCircle(Offset(x, mid), radius, Paint()..color = surface);
      canvas.drawCircle(
        Offset(x, mid),
        radius,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = interchange ? 3 : 2.5
          ..color = interchange ? ink : (below ?? above ?? ink),
      );
    }
  }

  @override
  bool shouldRepaint(_RailPainter old) =>
      old.above != above ||
      old.below != below ||
      old.node != node ||
      old.ink != ink ||
      old.surface != surface ||
      old.dense != dense ||
      old.anchor != anchor;
}
