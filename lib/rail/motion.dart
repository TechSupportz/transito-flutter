import 'package:flutter/animation.dart';

/// Timing shared by the MRT map and its sheet, so their parts move as one.
abstract final class RailMotion {
  /// Strong ease-out for motion answering the rider: the camera, journey reveal and dimming.
  static const out = Cubic(.23, 1, .32, 1);

  /// The iOS drawer curve, for the sheet's entrance and every move the app makes.
  static const drawer = Cubic(.32, .72, 0, 1);

  /// Content swaps and the header's resize, which the sheet's edge follows.
  static const swap = Duration(milliseconds: 220);

  /// Small state changes, and the fades kept under reduced motion.
  static const fade = Duration(milliseconds: 150);

  static const camera = Duration(milliseconds: 350);

  /// How long the sheet takes to move between stops when the app moves it, with [drawer]. The
  /// curve's steep start keeps it responsive; the length lets it settle like an iOS sheet.
  static const sheetMove = Duration(milliseconds: 500);

  /// A fade-through: the outgoing child is gone by 40% of the swap and the incoming one fills
  /// the rest, so the two never show at once. Both ease out in time; the outgoing curve runs on
  /// a reversing animation, so it reads as ease-in here.
  static const fadeIn = Interval(.4, 1, curve: Curves.easeOutCubic);
  static const fadeOut = Interval(.6, 1, curve: Curves.easeInCubic);

  /// How quickly a released sheet settles, in radians per second; matches the bus route sheet.
  static const sheetFrequency = 18.0;

  /// Carries a released drag's velocity into the sheet's settle. Critically damped, and callers
  /// cap the velocity at [sheetFrequency] times the distance left, so it never passes its stop.
  static final sheet = SpringDescription.withDampingRatio(
    mass: 1,
    stiffness: sheetFrequency * sheetFrequency,
  );
}
