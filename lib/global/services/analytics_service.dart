import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:posthog_flutter/posthog_flutter.dart';

/// Product analytics sent to PostHog. Users stay anonymous: nothing here identifies them.
///
/// Debug builds send nothing, so development and emulator sessions never reach the production
/// project. Events are kept to one per user decision (never per refresh, keystroke, or poll) so the
/// project stays readable.
class AnalyticsService {
  AnalyticsService._();

  /// Records a `$screen` for each named route; `null` in debug builds.
  static final PosthogObserver? observer = kDebugMode
      ? null
      : PosthogObserver(nameExtractor: _screenNameFor);

  /// The screen shown at the app's root route (`/`), which `MaterialApp.home` chooses. `null` when
  /// the root is `NavigatorScreen`, which reports its tabs itself.
  static String? rootScreenName;

  static String? _screenNameFor(RouteSettings settings) => switch (settings.name) {
    '/' => rootScreenName,
    'NavigatorScreen' => null,
    final String? name => name,
  };

  static void screen(String name) {
    if (observer == null) return;
    Posthog().screen(screenName: name);
  }

  static void capture(String event, [Map<String, Object>? properties]) {
    if (kDebugMode) {
      debugPrint('📈 $event ${properties ?? ''}');
      return;
    }
    Posthog().capture(eventName: event, properties: properties);
  }
}
