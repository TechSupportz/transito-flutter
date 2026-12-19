import 'package:flutter/services.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';
import 'package:transito/models/app/app_typography.dart';
import 'package:transito/rail/network.dart';
import 'package:transito/widgets/common/app_symbol.dart';
import 'package:transito/widgets/common/error_text.dart';
import 'package:transito/widgets/rail/rail_badge.dart';
import 'package:transito/widgets/search/search_shell.dart';

final _spaces = RegExp(r'\s+');
final _wordSplit = RegExp(r'[\s-]+');
final _partialCode = RegExp(r'^[a-z]+\d+$');
final _nonDigit = RegExp(r'\D');
final _lineSuffix = RegExp(r' (Line|LRT)$');

/// Stations matching [query] by name or code, best first: a code typed in full (NS22, "ns 22"),
/// then names that start with the query, then names with a word that does, then any match.
List<Station> searchStations(RailNetwork rail, String query) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return const [];
  final code = q.replaceAll(_spaces, '');
  final isPartialCode = _partialCode.hasMatch(code);
  int? rank(Station s) {
    final name = s.name.toLowerCase();
    if (s.codes.any((c) => c.toLowerCase() == code)) return 0;
    if (name.startsWith(q)) return 1;
    if (name.split(_wordSplit).any((w) => w.startsWith(q))) return 2;
    if (name.contains(q)) return 3;
    // A line prefix with part of a number, e.g. "ns2" for NS2 and NS20 to NS28.
    if (isPartialCode && s.codes.any((c) => c.toLowerCase().startsWith(code))) {
      return 4;
    }
    return null;
  }

  // Partial codes list in line order (NS20, NS21, ...); everything else alphabetically.
  int number(Station s) => int.parse(
    s.codes.firstWhere((c) => c.toLowerCase().startsWith(code)).replaceAll(_nonDigit, ''),
  );
  final ranked =
      [
        for (final s in rail.stations.values)
          if (rank(s) case final r?) (station: s, rank: r),
      ]..sort((a, b) {
        if (a.rank != b.rank) return a.rank - b.rank;
        if (a.rank == 4) return number(a.station) - number(b.station);
        return a.station.name.compareTo(b.station.name);
      });
  return [for (final r in ranked) r.station];
}

/// Every line once, in the order the official map lists them. Branches that share a line's
/// name (the Changi Airport branch of the East-West Line) ride along with it.
List<String> railLines(RailNetwork rail) {
  const order = ['NS', 'EW', 'NE', 'CC', 'DT', 'TE', 'BP', 'SK', 'PG'];
  final codes = [
    ...order.where(rail.names.containsKey),
    ...rail.names.keys.where((c) => !order.contains(c)),
  ];
  final seen = <String>{};
  return [
    for (final c in codes)
      if (seen.add(rail.names[c]!)) c,
  ];
}

/// Station search for the MRT map, in the same layout as place search. Line chips narrow the
/// results to one line, and offer to show that line on the map.
class StationSearchDialog extends StatefulWidget {
  const StationSearchDialog({
    super.key,
    required this.rail,
    required this.lineStations,
    required this.onStation,
    this.onLine,
    this.line,
    this.hint = 'Search stations...',
  });

  final RailNetwork rail;

  /// A line's stations in riding order.
  final List<Station> Function(String line) lineStations;
  final ValueChanged<Station> onStation;

  /// Shows a line on the map; without it, line chips only narrow the results.
  final ValueChanged<String>? onLine;
  final String hint;

  /// The line to start filtered to, e.g. the one highlighted on the map.
  final String? line;

  @override
  State<StationSearchDialog> createState() => _StationSearchDialogState();
}

class _StationSearchDialogState extends State<StationSearchDialog> {
  final _query = TextEditingController();
  final _focus = FocusNode();
  late String? _line = widget.line;
  late final List<Station> _allStations = widget.rail.stations.values.toList()
    ..sort((a, b) => a.name.compareTo(b.name));
  late final List<String> _lines = railLines(widget.rail);

  @override
  void dispose() {
    _query.dispose();
    _focus.dispose();
    super.dispose();
  }

  List<Station> get _results {
    final line = _line;
    if (_query.text.trim().isEmpty) {
      if (line != null) return widget.lineStations(line);
      return _allStations;
    }
    final found = searchStations(widget.rail, _query.text);
    if (line == null) return found;
    return [
      for (final s in found)
        if (s.codes.any((c) => RailNetwork.lineOf(c) == line)) s,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final rail = widget.rail;
    final results = _results;
    final line = _line;
    return SearchShell(
      controller: _query,
      focusNode: _focus,
      hint: widget.hint,
      autocorrect: false,
      onChanged: (_) => setState(() {}),
      onSubmitted: (_) {
        if (_query.text.trim().isNotEmpty && results.isNotEmpty) _pickStation(results.first);
      },
      onClear: () {
        _query.clear();
        setState(() {});
        _focus.requestFocus();
      },
      chips: [
        for (final code in _lines)
          ChoiceChip(
            label: Text(rail.names[code]!.replaceFirst(_lineSuffix, '')),
            selected: code == line,
            onSelected: (selected) => setState(() => _line = selected ? code : null),
            avatar: AnimatedOpacity(
              opacity: code == line ? 0.2 : 1.0,
              duration: const Duration(milliseconds: 300),
              curve: Easing.standard,
              child: Center(
                child: Container(
                  width: 14,
                  height: 14,
                  decoration: BoxDecoration(color: rail.colors[code], shape: BoxShape.circle),
                ),
              ),
            ),
          ),
      ],
      body: results.isEmpty
          ? const ErrorText(
              title: 'No stations found',
              message: 'Try a station name or a code like NS22.',
              icon: Symbols.train_rounded,
            )
          : ListView.separated(
              padding: const EdgeInsets.only(top: 16.0, bottom: 32.0, left: 12.0, right: 12.0),
              itemCount: results.length + (line == null ? 0 : 1),
              separatorBuilder: (context, index) => const SizedBox(height: 16),
              itemBuilder: (context, index) {
                if (line != null && index == 0) return _lineCard(context, line);
                final station = results[index - (line == null ? 0 : 1)];
                return _StationCard(
                  station: station,
                  rail: rail,
                  onTap: () => _pickStation(station),
                );
              },
            ),
    );
  }

  /// Heads a filtered list like the line sheet on the map, with a way to show the line there.
  Widget _lineCard(BuildContext context, String line) {
    final scheme = Theme.of(context).colorScheme;
    final count = widget.lineStations(line).length;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 0, 0, 0),
      child: Row(
        spacing: 12,
        children: [
          Container(
            width: 6,
            height: 44,
            decoration: BoxDecoration(
              color: widget.rail.colors[line],
              borderRadius: BorderRadius.circular(3),
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 2,
              children: [
                Text(
                  widget.rail.names[line]!,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.sectionTitle,
                ),
                Text(
                  '$count stations',
                  style: AppTypography.caption.copyWith(color: scheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
          if (widget.onLine case final onLine?)
            FilledButton.tonalIcon(
              onPressed: () {
                HapticFeedback.selectionClick();
                Navigator.pop(context);
                onLine(line);
              },
              icon: const AppSymbol(Symbols.map_rounded, fill: true),
              label: const Text('Show on map'),
            ),
        ],
      ),
    );
  }

  void _pickStation(Station station) {
    HapticFeedback.selectionClick();
    Navigator.pop(context);
    widget.onStation(station);
  }
}

/// A station result, styled like a place result.
class _StationCard extends StatelessWidget {
  const _StationCard({required this.station, required this.rail, required this.onTap});

  final Station station;
  final RailNetwork rail;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      customBorder: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Ink(
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surfaceContainer,
          borderRadius: BorderRadius.circular(12),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 6,
          children: [
            Text(
              station.name,
              overflow: TextOverflow.fade,
              maxLines: 1,
              softWrap: false,
              style: AppTypography.cardTitle,
            ),
            StationCodes(station: station, rail: rail, dense: true),
          ],
        ),
      ),
    );
  }
}
