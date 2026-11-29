import 'package:chucker_flutter/chucker_flutter.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:goal_master_admin/core/routing/routes.dart';

final GlobalKey<NavigatorState> parentKey = GlobalKey<NavigatorState>();

extension GoRouterExtension on GoRouter {
  void popUntilPath(BuildContext context, String ancestorPath) {
    while (routerDelegate.currentConfiguration.matches.last.matchedLocation !=
        ancestorPath) {
      if (!context.canPop()) {
        return;
      }
      context.pop();
    }
  }

  static dynamic back([dynamic popValue]) {
    return parentKey.currentState?.pop(popValue);
  }
}

abstract class AppRouter {
  static GoRouter? _router;

  /// The most recently created router — usable for imperative navigation
  /// (e.g. from a push-notification tap handler) where no BuildContext is
  /// available to call `GoRouter.of(context)`.
  static GoRouter get router => _router!;
  static bool get hasRouter => _router != null;

  /// The app's one router: created on the first call, then the SAME
  /// instance on every later call — [initialRoute] only matters the first
  /// time.
  ///
  /// The app root asks for its router from inside `ScreenUtilInit`'s
  /// builder, which re-runs on every MediaQuery size change (rotating the
  /// phone, split screen, keyboard-less resizes). Building a fresh
  /// [GoRouter] there restarted navigation at the route resolved at launch
  /// — the login screen for anyone who launched logged out — so rotating
  /// after logging in looked like being logged out.
  ///
  /// [routes] exists for tests only; production always uses [appRoutes].
  static GoRouter routerFor(String initialRoute, {List<RouteBase>? routes}) {
    return _router ??= createRouter(initialRoute, routes: routes);
  }

  /// Always builds a NEW router (resetting navigation to [initialRoute]).
  /// The app root must use [routerFor] instead.
  static GoRouter createRouter(String initialRoute, {List<RouteBase>? routes}) {
    return _router = GoRouter(
      navigatorKey: parentKey,
      observers: [ChuckerFlutter.navigatorObserver],
      routes: routes ?? appRoutes,
      initialLocation: initialRoute,
    );
  }

  /// Forgets the router so the next [routerFor] builds a fresh one (tests).
  @visibleForTesting
  static void resetForTesting() {
    _router?.dispose();
    _router = null;
  }
}
