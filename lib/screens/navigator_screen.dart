import 'dart:io';

import 'package:animations/animations.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';
import "package:native_glass_navbar/native_glass_navbar.dart";
import 'package:provider/provider.dart';
import 'package:transito/global/providers/common_provider.dart';
import 'package:transito/global/services/analytics_service.dart';
import 'package:transito/screens/favourites/favourites_screen.dart';
import 'package:transito/screens/main/mrt_map_screen.dart';
import 'package:transito/screens/main/nearby_screen.dart';
import 'package:transito/global/providers/quick_start_tour_provider.dart';
import 'package:transito/screens/search/map_search_screen.dart';
import 'package:transito/widgets/common/animated_index_stack.dart';
import 'package:transito/widgets/common/app_symbol.dart';
import 'package:upgrader/upgrader.dart';

class NavigatorScreen extends StatefulWidget {
  const NavigatorScreen({super.key, this.initialPageIndex = 0});
  final int initialPageIndex;

  @override
  State<NavigatorScreen> createState() => _NavigatorScreenState();
}

class _NavigatorScreenState extends State<NavigatorScreen> with RouteAware {
  /// Screen names reported to analytics for each tab, matching the tab screens' class names.
  static const List<String> _pageScreenNames = [
    'NearbyScreen',
    'FavouritesScreen',
    'MapSearchScreen',
  ];

  int _pageIndex = 0;

  /// The route this screen is subscribed to for analytics; `null` while not tracked, such as
  /// inside the quick start tour's own navigator.
  ModalRoute<dynamic>? _trackedRoute;

  final NearbyScreenController _nearbyScreenController = NearbyScreenController();
  final FavouritesScreenController _favouritesScreenController = FavouritesScreenController();
  final MapSearchScreenController _mapSearchScreenController = MapSearchScreenController();
  final List<ValueNotifier<bool>> _pageActivity = List<ValueNotifier<bool>>.generate(
    3,
    (_) => ValueNotifier<bool>(false),
  );

  late final List<Widget?> _pages;

  @override
  void initState() {
    super.initState();
    _pageIndex = widget.initialPageIndex;
    _pageActivity[_pageIndex].value = true;

    _pages = <Widget?>[
      _createPage(0),
      null,
      _createPage(2),
    ];
    if (_pageIndex == 1) {
      _pages[1] = _createPage(1);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final ModalRoute<dynamic>? route = ModalRoute.of(context);
    final bool isAppRoute = route?.navigator == Navigator.maybeOf(context, rootNavigator: true);
    final ModalRoute<dynamic>? trackedRoute = isAppRoute ? route : null;
    if (trackedRoute == _trackedRoute) return;

    AnalyticsService.observer?.unsubscribe(this);
    _trackedRoute = trackedRoute;
    // Subscribing calls didPush, which reports the opening tab
    if (trackedRoute != null) AnalyticsService.observer?.subscribe(this, trackedRoute);
  }

  @override
  void didPush() => _reportPage();

  @override
  void didPopNext() => _reportPage();

  void _reportPage() {
    if (_trackedRoute == null) return;
    AnalyticsService.screen(_pageScreenNames[_pageIndex]);
  }

  Widget _createPage(int index) {
    return switch (index) {
      0 => NearbyScreen(
        controller: _nearbyScreenController,
        isActive: _pageActivity[0],
      ),
      1 => FavouritesScreen(
        controller: _favouritesScreenController,
        isActive: _pageActivity[1],
      ),
      2 => MapSearchScreen(controller: _mapSearchScreenController),
      _ => throw RangeError.index(index, _pages),
    };
  }

  void _selectPage(int index) {
    if (index == _pageIndex) return;

    setState(() {
      _pages[index] ??= _createPage(index);
      _pageIndex = index;
    });

    for (int page = 0; page < _pageActivity.length; page++) {
      _pageActivity[page].value = page == index;
    }
    _reportPage();

    final QuickStartTargetRegistry? tutorial = QuickStartTargetScope.maybeOf(context);
    if (index == 0) {
      tutorial?.activate(QuickStartTarget.nearbyTab);
    } else if (index == 1) {
      tutorial?.activate(QuickStartTarget.favouritesTab);
    } else if (index == 2) {
      tutorial?.activate(QuickStartTarget.searchTab);
    }
  }

  List<Widget> get _mountedPages => List<Widget>.generate(
    _pages.length,
    (int index) => _pages[index] ?? SizedBox.shrink(key: ValueKey<String>('unmounted-page-$index')),
  );

  @override
  void dispose() {
    AnalyticsService.observer?.unsubscribe(this);
    for (final ValueNotifier<bool> activity in _pageActivity) {
      activity.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    bool supportsLiquidGlass = context.watch<CommonProvider>().supportsLiquidGlass;
    bool isUserCenter = context.watch<CommonProvider>().isUserCenter;

    var materialNavigationBar = NavigationBar(
      backgroundColor: Theme.of(context).colorScheme.surfaceContainerLow,
      shadowColor: Theme.of(context).colorScheme.shadow,
      destinations: <NavigationDestination>[
        NavigationDestination(
          key: Platform.isIOS
              ? null
              : QuickStartTargetScope.keyOf(context, QuickStartTarget.nearbyTab),
          icon: AppSymbol(Symbols.explore_rounded, fill: true),
          label: "Nearby",
        ),
        NavigationDestination(
          key: Platform.isIOS
              ? null
              : QuickStartTargetScope.keyOf(context, QuickStartTarget.favouritesTab),
          icon: AppSymbol(Symbols.favorite_rounded, fill: true),
          label: "Favourites",
        ),
        NavigationDestination(
          key: Platform.isIOS
              ? null
              : QuickStartTargetScope.keyOf(context, QuickStartTarget.searchTab),
          icon: GestureDetector(
            child: AppSymbol(Symbols.map_search_rounded, fill: true),
            onTap: () => _selectPage(2),
            onDoubleTap: () => Navigator.of(context).push(buildMrtMapRoute(context)),
          ),
          label: "Search",
        ),
      ],
      selectedIndex: _pageIndex,
      height: 72,
      labelBehavior: NavigationDestinationLabelBehavior.onlyShowSelected,
      // updates _pageIndex and animates the page transition
      onDestinationSelected: _selectPage,
    );

    final QuickStartTargetRegistry? tutorial = QuickStartTargetScope.maybeOf(context);
    Widget buildNativeGlassNavBar([Key? key]) => NativeGlassNavBar(
      key: key,
      tabs: [
        NativeGlassNavBarItem(label: 'Nearby', symbol: 'safari.fill'),
        NativeGlassNavBarItem(label: 'Favourites', symbol: 'heart.fill'),
        NativeGlassNavBarItem(label: 'Search', symbol: 'map.fill'),
      ],
      actionButton: TabBarActionButton(
        symbol: _pageIndex == 0
            ? 'arrow.clockwise'
            : _pageIndex == 1
            ? 'square.and.pencil'
            : _pageIndex == 2
            ? isUserCenter
                  ? 'location.fill'
                  : 'location'
            : 'circle',
        onTap: () {
          switch (_pageIndex) {
            case 0:
              _nearbyScreenController.refresh();
              break;
            case 1:
              _favouritesScreenController.manageFavourites();
              break;
            case 2:
              _mapSearchScreenController.animateToUserLocation();
              break;
            default:
          }
        },
      ),
      currentIndex: _pageIndex,
      tintColor: Theme.of(context).colorScheme.primary,
      fallback:
          materialNavigationBar, // Fallback to material nav bar if liquid glass is not supported
      onTap: _selectPage,
    );

    final Widget nativeGlassNavBar = tutorial == null
        ? buildNativeGlassNavBar()
        : AnimatedBuilder(
            animation: tutorial,
            builder: (BuildContext context, Widget? child) {
              final Key? key = switch (tutorial.activeTarget) {
                QuickStartTarget.nearbyTab => tutorial.keyFor(QuickStartTarget.nearbyTab),
                QuickStartTarget.favouritesTab => tutorial.keyFor(
                  QuickStartTarget.favouritesTab,
                ),
                QuickStartTarget.searchTab => tutorial.keyFor(QuickStartTarget.searchTab),
                _ => null,
              };
              return buildNativeGlassNavBar(key);
            },
          );

    return Scaffold(
      extendBody: supportsLiquidGlass ? true : false,
      body: UpgradeAlert(
        upgrader: Upgrader(
          countryCode: "SG",
        ),
        child: AnimatedIndexedStack(
          transitionBuilder:
              (
                Widget child,
                Animation<double> animation,
                Animation<double> secondaryAnimation,
              ) {
                return FadeThroughTransition(
                  animation: animation,
                  secondaryAnimation: secondaryAnimation,
                  child: child,
                );
              },
          index: _pageIndex,
          children: _mountedPages,
        ),
      ),
      bottomNavigationBar: Platform.isIOS ? nativeGlassNavBar : materialNavigationBar,
    );
  }
}
