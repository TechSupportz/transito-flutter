import 'package:material_ui/material_ui.dart';
import 'package:transito/models/app/app_typography.dart';
import 'package:transito/rail/network.dart';

/// A station or line code on its line colour, as on station signage.
class RailCodeBadge extends StatelessWidget {
  const RailCodeBadge(this.code, {super.key, required this.color, this.dense = false});

  final String code;
  final Color color;

  /// Smaller, for secondary rows such as interchange codes in a stop list.
  final bool dense;

  /// Black or white, whichever reads on [background].
  static Color onLine(Color background) =>
      background.computeLuminance() > .4 ? const Color(0xFF1A1A1A) : const Color(0xFFFFFFFF);

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.symmetric(horizontal: dense ? 6 : 8, vertical: 1),
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(dense ? 6 : 8),
      ),
      child: Text(
        spacedCode(code),
        maxLines: 1,
        softWrap: false,
        style: AppBusTypography.busInfoChipLabel.copyWith(
          fontSize: dense ? 12 : 14,
          color: onLine(color),
        ),
      ),
    );
  }
}

/// Every code of [station], each on its own line colour.
class StationCodes extends StatelessWidget {
  const StationCodes({
    super.key,
    required this.station,
    required this.rail,
    this.dense = false,
    this.except,
  });

  final Station station;
  final RailNetwork rail;
  final bool dense;

  /// A line whose code is left out, e.g. the line a stop list is already showing.
  final String? except;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: dense ? 4 : 6,
      runSpacing: 4,
      children: [
        for (final code in station.codes)
          if (RailNetwork.lineOf(code) != except)
            RailCodeBadge(code, color: rail.colors[RailNetwork.lineOf(code)]!, dense: dense),
      ],
    );
  }
}

/// A code as printed on the official map, with a thin space before the number: NS 24.
String spacedCode(String code) =>
    code.replaceFirstMapped(RegExp(r'^([A-Z]+)(\d+)$'), (m) => '${m[1]}\u2009${m[2]}');

/// The code [station] carries on [line], e.g. NS24 for Dhoby Ghaut on the North-South Line.
String codeOn(Station station, String line) =>
    station.codes.firstWhere((c) => RailNetwork.lineOf(c) == line, orElse: () => line);

/// Whether [head] names a loop or service rather than a destination, e.g. Clockwise.
bool _named(String head) {
  final lower = head.toLowerCase();
  return lower.contains('clockwise') || lower.contains('loop') || lower.contains('service');
}

/// A service without the place its line is already named for: "East Loop (Inner)" rather than
/// "Sengkang East Loop (Inner)", "Service A" rather than "Choa Chu Kang Service A".
String _service(String head) => head.toLowerCase().endsWith('clockwise')
    ? head.toLowerCase()
    : RegExp(r'(?:East Loop|West Loop|Service)\b.*').firstMatch(head)?.group(0) ?? head;

/// Where a ride starts: "East-West Line towards Pasir Ris", or "Circle Line · clockwise".
String rideOn(String lineName, String head) =>
    _named(head) ? '$lineName · ${_service(head)}' : '$lineName towards $head';

/// Which train to take at a transfer: "Towards Expo", or "Take the clockwise train".
String boarding(String head) => _named(head) ? 'Take the ${_service(head)} train' : 'Towards $head';
