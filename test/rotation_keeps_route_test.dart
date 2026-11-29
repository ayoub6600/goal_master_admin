import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:goal_master_admin/core/routing/app_router.dart';
import 'package:goal_master_admin/core/routing/routes_keys.dart';

/// Regression: logging in and then rotating the phone dropped the manager
/// back on the login screen.
///
/// The app root builds `MaterialApp.router` inside `ScreenUtilInit`'s
/// builder, which re-runs on every MediaQuery size change. It used to call
/// `AppRouter.createRouter(initialRoute)` there, so each rotation built a
/// brand-new GoRouter starting at the route resolved at launch — `kLogin`
/// for anyone who launched logged out. This pumps the same shape as
/// `MyApp` (ScreenUtilInit builder → MaterialApp.router) and rotates.
void main() {
  final routes = <RouteBase>[
    GoRoute(
      path: RoutesKeys.kLogin,
      builder: (_, __) => const Scaffold(body: Text('login screen')),
    ),
    GoRoute(
      path: RoutesKeys.kHome,
      builder: (_, __) => const Scaffold(body: Text('home screen')),
    ),
  ];

  setUp(AppRouter.resetForTesting);
  tearDown(AppRouter.resetForTesting);

  void setPortrait(WidgetTester tester) {
    tester.view.devicePixelRatio = 3.0;
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
  }

  void setLandscape(WidgetTester tester) {
    tester.view.physicalSize = const Size(844 * 3, 390 * 3);
  }

  testWidgets(
      'rotating to landscape after logging in keeps the logged-in screen '
      'and the same router', (tester) async {
    addTearDown(tester.view.reset);
    setPortrait(tester);

    final routersSeen = <GoRouter>[];
    var builderRuns = 0;

    // Launched logged out → the launch-time initial route is the login.
    await tester.pumpWidget(
      ScreenUtilInit(
        designSize: const Size(390, 844),
        builder: (_, __) {
          builderRuns++;
          final router = AppRouter.routerFor(RoutesKeys.kLogin, routes: routes);
          routersSeen.add(router);
          return MaterialApp.router(routerConfig: router);
        },
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('login screen'), findsOneWidget);

    // Log in: the login flow navigates to home (AppStartCubit is untouched).
    AppRouter.router.go(RoutesKeys.kHome);
    await tester.pumpAndSettle();
    expect(find.text('home screen'), findsOneWidget);

    final runsBeforeRotation = builderRuns;

    setLandscape(tester);
    await tester.pumpAndSettle();

    // The rotation really re-ran the ScreenUtilInit builder (the trigger)…
    expect(builderRuns, greaterThan(runsBeforeRotation));
    // …but navigation survived it.
    expect(find.text('home screen'), findsOneWidget);
    expect(find.text('login screen'), findsNothing);
    expect(
      AppRouter.router.routerDelegate.currentConfiguration.uri.path,
      RoutesKeys.kHome,
    );
    expect(routersSeen.every((r) => identical(r, routersSeen.first)), isTrue);

    // And back to portrait.
    setPortrait(tester);
    await tester.pumpAndSettle();
    expect(find.text('home screen'), findsOneWidget);
  });

  test('routerFor returns one router; later initial routes are ignored', () {
    final first = AppRouter.routerFor(RoutesKeys.kLogin, routes: routes);
    final second = AppRouter.routerFor(RoutesKeys.kHome, routes: routes);
    expect(identical(first, second), isTrue);
    expect(identical(AppRouter.router, first), isTrue);
  });
}
