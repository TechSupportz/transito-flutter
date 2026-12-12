import 'package:flutter/animation.dart';

/// Timing shared by the MRT map and its sheet, so their parts move as one.
abstract final class RailMotion {
  /// Strong ease-out for motion answering the rider: the camera, journey reveal and dimming.
  static const out = Cubic(.23, 1, .32, 1);

  /// The iOS drawer curve, for the sheet's entrance and tap-driven snaps.
  static const drawer = Cubic(.32, .72, 0, 1);

  /// Content swaps and the header's resize, which the sheet's edge follows.
  static const swap = Duration(milliseconds: 220);

  /// Small state changes, and the fades kept under reduced motion.
  static const fade = Duration(milliseconds: 150);

  static const camera = Duration(milliseconds: 350);

  /// A fade-through: the outgoing child is gone by 40% of the swap and the incoming one fills
  /// the rest, so the two never show at once. Both ease out in time; the outgoing curve runs on
  /// a reversing animation, so it reads as ease-in here.
  static const fadeIn = Interval(.4, 1, curve: Curves.easeOutCubic);
  static const fadeOut = Interval(.6, 1, curve: Curves.easeInCubic);

  /// Carries a released drag's velocity into the sheet's settle, without overshoot.
  static final sheet = SpringDescription.withDampingRatio(mass: 1, stiffness: 250, ratio: 1);
}
