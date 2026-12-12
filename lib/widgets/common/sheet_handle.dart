import 'package:material_ui/material_ui.dart';

/// A chevron that points up while a sheet is collapsed and bends through a flat bar to point
/// down as it expands, hinting which way the sheet moves.
class SheetHandle extends StatelessWidget {
  const SheetHandle({super.key, required this.progress});

  /// 0 when collapsed, 1 when expanded.
  final double progress;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      size: const Size(30, 9),
      painter: _SheetHandlePainter(
        progress: progress.clamp(0, 1),
        color: Theme.of(context).colorScheme.onSurfaceVariant.withValues(alpha: 0.4),
      ),
    );
  }
}

class _SheetHandlePainter extends CustomPainter {
  const _SheetHandlePainter({required this.progress, required this.color});

  final double progress;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    const stroke = 4.0;
    final bend = (size.height - stroke) / 2 * (1 - 2 * progress);
    final midY = size.height / 2;
    final path = Path()
      ..moveTo(stroke / 2, midY + bend)
      ..lineTo(size.width / 2, midY - bend)
      ..lineTo(size.width - stroke / 2, midY + bend);
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(_SheetHandlePainter oldDelegate) =>
      oldDelegate.progress != progress || oldDelegate.color != color;
}
