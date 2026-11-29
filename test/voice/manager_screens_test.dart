import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:goal_master_admin/core/routing/routes_keys.dart';
import 'package:goal_master_admin/features/layout/presentation/manager/layout_cubit.dart';
import 'package:goal_master_admin/features/layout/presentation/manager/layout_state.dart';
import 'package:goal_master_admin/features/voice/manager_screens.dart';
import 'package:goal_master_admin/features/voice/tool_display.dart';

void main() {
  group('open_screen keys → the manager app (API.md «Round 3»)', () {
    const routes = {
      'add_booking': RoutesKeys.kAddBooking,
      'customers': RoutesKeys.kCustomerView,
      'monthly': RoutesKeys.kMonthlyBookingView,
      'wallet': RoutesKeys.kManagerWallet,
      'payment_settings': RoutesKeys.kManagerPaymentSettings,
      'cancellation_policy': RoutesKeys.kManagerCancellationPolicy,
      'subscription': RoutesKeys.kManagerSubscription,
      'venue_profile': RoutesKeys.kVenueProfile,
      'notifications': RoutesKeys.kNotification,
      'support': RoutesKeys.kSupportChat,
      'marketing': RoutesKeys.kManagerMarketingCampaigns,
      'cancellation_exceptions': RoutesKeys.kCancellationExceptions,
    };

    test('every screen key of the contract has a target', () {
      const contract = [
        'home', 'bookings', 'booking', 'add_booking', 'customers', 'monthly', 'wallet', 'payment_settings', //
        'cancellation_policy', 'subscription', 'venue_profile', 'notifications', 'support', 'profile', 'marketing',
        'cancellation_exceptions',
      ];
      for (final k in contract) {
        expect(managerScreenTarget(VoiceScreenAction(screen: k, id: k == 'booking' ? 11 : null)), isNotNull, reason: k);
      }
    });

    test('routes', () {
      routes.forEach((key, route) {
        expect(managerScreenTarget(VoiceScreenAction(screen: key)), ManagerScreenTarget.route(route), reason: key);
      });
    });

    test('tabs inside home, the booking by id, unknown ignored', () {
      expect(managerScreenTarget(const VoiceScreenAction(screen: 'home')), const ManagerScreenTarget.tab(NavBarElement.home));
      expect(managerScreenTarget(const VoiceScreenAction(screen: 'bookings')), const ManagerScreenTarget.tab(NavBarElement.booking));
      expect(managerScreenTarget(const VoiceScreenAction(screen: 'profile')), const ManagerScreenTarget.tab(NavBarElement.profile));
      expect(managerScreenTarget(const VoiceScreenAction(screen: 'booking', id: 11)), const ManagerScreenTarget.route(RoutesKeys.kBookingItemsDetails, extra: 11));
      expect(managerScreenTarget(const VoiceScreenAction(screen: 'booking')), const ManagerScreenTarget.tab(NavBarElement.booking));
      expect(managerScreenTarget(const VoiceScreenAction(screen: 'settings')), isNull);
    });

    testWidgets('openManagerScreen pushes the route, switches the tab, ignores unknown keys', (tester) async {
      final seen = <String>[];
      Widget page(String name) => Scaffold(body: Text(name));
      final router = GoRouter(
        initialLocation: RoutesKeys.kHome,
        routes: [
          GoRoute(path: RoutesKeys.kHome, builder: (_, __) => page('home')),
          for (final r in [...routes.values, RoutesKeys.kBookingItemsDetails])
            GoRoute(
              path: r,
              builder: (_, state) {
                seen.add('$r${state.extra == null ? '' : ':${state.extra}'}');
                return page(r);
              },
            ),
        ],
      );
      addTearDown(router.dispose);
      final layout = LayoutCubit();
      addTearDown(layout.close);
      await tester.pumpWidget(MaterialApp.router(routerConfig: router));

      expect(openManagerScreen(const VoiceScreenAction(screen: 'wallet'), router: router, layout: layout), isTrue);
      await tester.pumpAndSettle();
      expect(find.text(RoutesKeys.kManagerWallet), findsOneWidget);

      // Already on top: not pushed twice.
      final depth = router.routerDelegate.currentConfiguration.matches.length;
      openManagerScreen(const VoiceScreenAction(screen: 'wallet'), router: router, layout: layout);
      await tester.pumpAndSettle();
      expect(router.routerDelegate.currentConfiguration.matches.length, depth);

      openManagerScreen(const VoiceScreenAction(screen: 'booking', id: 11), router: router, layout: layout);
      await tester.pumpAndSettle();
      expect(seen, contains('${RoutesKeys.kBookingItemsDetails}:11'));
      expect(router.routerDelegate.currentConfiguration.matches.last.matchedLocation, RoutesKeys.kBookingItemsDetails);

      openManagerScreen(const VoiceScreenAction(screen: 'bookings'), router: router, layout: layout);
      await tester.pumpAndSettle();
      expect(find.text('home'), findsOneWidget, reason: 'back to the home layout');
      expect(layout.state.activeScreen, NavBarElement.booking);

      expect(openManagerScreen(const VoiceScreenAction(screen: 'nowhere'), router: router, layout: layout), isFalse);
    });
  });
}
