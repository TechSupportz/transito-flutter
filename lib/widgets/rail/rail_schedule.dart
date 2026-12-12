import 'dart:async';

import 'package:jiffy/jiffy.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:transito/models/app/app_typography.dart';
import 'package:transito/rail/network.dart';
import 'package:transito/widgets/common/app_symbol.dart';
import 'package:transito/widgets/rail/rail_badge.dart';

/// First and last trains from a station, grouped by line and direction like station signage.
///
/// Within a direction, trains that stop short are listed with their own last train, earliest
/// first, so a rider can see when the last train to the end of the line leaves.
class RailSchedule extends StatefulWidget {
  const RailSchedule({super.key, required this.station, required this.rail});

  final Station station;
  final RailNetwork rail;

  @override
  State<RailSchedule> createState() => _RailScheduleState();
}

class _RailScheduleState extends State<RailSchedule> {
  DateTime? _chosen;
  late final Timer _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(minutes: 1), (_) => setState(() {}));
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final rail = widget.rail;
    final now = RailNetwork.now();
    final today = DateTime.utc(now.year, now.month, now.day);
    final yesterday = today.subtract(const Duration(days: 1));
    // After midnight, the previous service day's trains may still be running.
    final overnight = rail
        .departures(widget.station, yesterday)
        .any((d) => yesterday.add(Duration(seconds: d.last)).isAfter(now));
    final days = [
      if (overnight) yesterday,
      for (int i = 0; i < 7; i++) today.add(Duration(days: i)),
    ];
    final day = _chosen ?? days.first;

    String dayLabel(DateTime date) {
      final offset = date.difference(today).inDays;
      return switch (offset) {
        -1 => 'Overnight',
        0 => overnight ? 'Later today' : 'Today',
        1 => 'Tomorrow',
        _ => Jiffy.parseFromDateTime(date).format(pattern: 'EEE d'),
      };
    }

    String fullLabel(DateTime date) => date.difference(today).inDays.abs() <= 1
        ? dayLabel(date)
        : Jiffy.parseFromDateTime(date).format(pattern: 'EEEE d MMM');

    String time(int seconds) =>
        TimeOfDay.fromDateTime(day.add(Duration(seconds: seconds))).format(context);

    // Line → next stop → departures, with lines in the station's code order.
    final groups = <String, Map<String, List<Departure>>>{};
    final order = [for (final c in widget.station.codes) RailNetwork.lineOf(c)];
    final departures = rail.departures(widget.station, day)
      ..sort((a, b) {
        final line = _rank(order, a.line).compareTo(_rank(order, b.line));
        return line != 0 ? line : a.last.compareTo(b.last);
      });
    for (final d in departures) {
      ((groups[d.line] ??= {})[d.via] ??= []).add(d);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 16, right: 8),
          child: Row(
            children: [
              Expanded(child: Text('First and last trains', style: AppTypography.cardTitle)),
              // One compact choice beside the title, rather than a row of chips that runs off
              // the edge.
              MenuAnchor(
                alignmentOffset: const Offset(0, 4),
                // A raised surface, so the menu stands apart from the sheet it opens over.
                style: MenuStyle(
                  backgroundColor: WidgetStatePropertyAll(scheme.surfaceContainerHighest),
                  elevation: const WidgetStatePropertyAll(6),
                  shape: WidgetStatePropertyAll(
                    RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                  ),
                ),
                menuChildren: [
                  for (final date in days)
                    MenuItemButton(
                      onPressed: () => setState(() => _chosen = date),
                      trailingIcon: date == day
                          ? AppSymbol(Symbols.check_rounded, size: 20, color: scheme.primary)
                          : null,
                      child: Text(fullLabel(date)),
                    ),
                ],
                builder: (context, menu, _) => TextButton.icon(
                  onPressed: () => menu.isOpen ? menu.close() : menu.open(),
                  iconAlignment: IconAlignment.end,
                  icon: const AppSymbol(Symbols.expand_more_rounded, size: 20),
                  label: Text(dayLabel(day)),
                ),
              ),
            ],
          ),
        ),
        if (groups.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 24, 16, 8),
            child: Text(
              'No train times for this day',
              style: AppTypography.body.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
        for (final MapEntry(key: line, value: directions) in groups.entries) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 20, 16, 8),
            child: Row(
              spacing: 10,
              children: [
                RailCodeBadge(line, color: rail.colors[line]!),
                Flexible(
                  child: Text(
                    line == 'CG' ? 'Changi Airport branch' : rail.names[line]!,
                    style: AppTypography.body.copyWith(fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
          ),
          for (final MapEntry(key: via, value: rows) in directions.entries)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              child: _DirectionCard(
                via: via,
                rows: rows,
                time: time,
                departed: (d) => day.add(Duration(seconds: d.last)).isBefore(now),
              ),
            ),
        ],
        if (RailNetwork.dateKey(day) > rail.validUntil)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 8,
              children: [
                AppSymbol(Symbols.info_rounded, size: 18, color: scheme.onSurfaceVariant),
                Expanded(
                  child: Text(
                    'Based on the regular timetable, published until '
                    '${Jiffy.parse('${rail.validUntil}', pattern: 'yyyyMMdd').format(pattern: 'd MMM y')}. '
                    'Public holiday times may differ.',
                    style: AppTypography.caption.copyWith(color: scheme.onSurfaceVariant),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  static int _rank(List<String> order, String line) {
    final i = order.indexOf(line);
    return i < 0 ? order.length : i;
  }
}

/// One direction of a line: its next stop, then a row per destination with first and last times.
class _DirectionCard extends StatelessWidget {
  const _DirectionCard({
    required this.via,
    required this.rows,
    required this.time,
    required this.departed,
  });

  final String via;
  final List<Departure> rows;
  final String Function(int seconds) time;
  final bool Function(Departure) departed;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final heading = AppTypography.caption.copyWith(color: scheme.onSurfaceVariant);
    final first = AppTypography.body.copyWith(
      color: scheme.onSurfaceVariant,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final last = AppTypography.body.copyWith(
      fontWeight: FontWeight.w700,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    Widget firstTime(Departure d) => Semantics(
      label: d.first == d.last
          ? 'Only train at ${time(d.first)}'
          : 'First train at ${time(d.first)}',
      excludeSemantics: true,
      // A single train has no separate first time.
      child: Text(
        d.first == d.last ? '1 train' : time(d.first),
        textAlign: TextAlign.end,
        style: first,
      ),
    );
    Widget lastTime(Departure d) {
      final gone = departed(d);
      return Semantics(
        label: gone
            ? 'Last train scheduled for ${time(d.last)}. Time has passed.'
            : 'Last train at ${time(d.last)}',
        excludeSemantics: true,
        child: Text(
          time(d.last),
          textAlign: TextAlign.end,
          style: gone
              ? last.copyWith(
                  fontWeight: FontWeight.w500,
                  color: scheme.onSurfaceVariant,
                  decoration: TextDecoration.lineThrough,
                )
              : last,
        ),
      );
    }

    Widget destination(Departure d) => Text(
      d.towards,
      style: AppTypography.body.copyWith(
        fontWeight: FontWeight.w500,
        color: departed(d) ? scheme.onSurfaceVariant : scheme.onSurface,
      ),
    );
    final title = Text.rich(
      TextSpan(
        children: [
          const TextSpan(text: 'Next stop  '),
          TextSpan(
            text: via,
            style: heading.copyWith(fontWeight: FontWeight.w600, color: scheme.onSurface),
          ),
        ],
      ),
      style: heading,
    );
    // Large text stacks each destination above its times rather than squeezing the name.
    final stacked = MediaQuery.textScalerOf(context).scale(16) > 20;
    return Material(
      color: scheme.surfaceContainer,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
        child: stacked
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  title,
                  for (final d in rows)
                    Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: 2,
                        children: [
                          destination(d),
                          Wrap(
                            spacing: 16,
                            children: [
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                spacing: 6,
                                children: [
                                  Text('First', style: heading),
                                  firstTime(d),
                                ],
                              ),
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                spacing: 6,
                                children: [
                                  Text('Last', style: heading),
                                  lastTime(d),
                                ],
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                ],
              )
            : Table(
                columnWidths: const {
                  0: FlexColumnWidth(),
                  1: IntrinsicColumnWidth(),
                  2: IntrinsicColumnWidth(),
                },
                defaultVerticalAlignment: TableCellVerticalAlignment.middle,
                children: [
                  TableRow(
                    children: [
                      Padding(padding: const EdgeInsets.only(bottom: 4), child: title),
                      Padding(
                        padding: const EdgeInsets.only(left: 12, bottom: 4),
                        child: Text('First', textAlign: TextAlign.end, style: heading),
                      ),
                      Padding(
                        padding: const EdgeInsets.only(left: 16, bottom: 4),
                        child: Text('Last', textAlign: TextAlign.end, style: heading),
                      ),
                    ],
                  ),
                  for (final d in rows)
                    TableRow(
                      children: [
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          child: destination(d),
                        ),
                        Padding(padding: const EdgeInsets.only(left: 12), child: firstTime(d)),
                        Padding(padding: const EdgeInsets.only(left: 16), child: lastTime(d)),
                      ],
                    ),
                ],
              ),
      ),
    );
  }
}
